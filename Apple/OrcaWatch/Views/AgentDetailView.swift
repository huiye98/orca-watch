import OrcaCore
import SwiftUI

struct AgentDetailView: View {
    let store: WatchSessionStore
    let agent: AgentSummary

    @Environment(\.scenePhase) private var scenePhase
    @State private var detail: AgentDetailPayload?
    @State private var isLoading = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var actionFeedback: String?
    @State private var showReplySheet = false
    @State private var showCancelConfirm = false

    init(store: WatchSessionStore, agent: AgentSummary, initialDetail: AgentDetailPayload? = nil) {
        self.store = store
        self.agent = agent
        _detail = State(initialValue: initialDetail)
    }

    private var currentState: AgentRunState {
        detail?.state ?? agent.effectiveState
    }

    private var isWorking: Bool {
        detail?.isWorking ?? (agent.effectiveState == .working)
    }

    private var hasPendingPrompts: Bool {
        !(detail?.pendingPrompts.isEmpty ?? true)
    }

    private var isStaticPreviewMode: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["ORCA_WATCH_SHOW_DETAIL"] == "1"
        #else
        return false
        #endif
    }

    private var shouldAutoRefresh: Bool {
        isWorking && scenePhase == .active && !isSubmitting && !isStaticPreviewMode
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: hasPendingPrompts ? 5 : 7) {
                headerCard

                if let actionFeedback {
                    Text(actionFeedback)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 4)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }

                // Pending permission approvals or AskUserQuestion cards pinned to top
                if let prompts = detail?.pendingPrompts, !prompts.isEmpty {
                    ForEach(prompts) { prompt in
                        PromptApprovalCard(
                            prompt: prompt,
                            isSubmitting: isSubmitting
                        ) { option in
                            Task { await submitPromptResponse(prompt: prompt, option: option) }
                        }
                    }
                }

                // Primary quick action bar
                actionButtons

                // Recent conversation / tool timeline
                timelineSection
            }
            .padding(.horizontal, 3)
            .padding(.bottom, 16)
        }
        .navigationTitle(agent.compactEngineName)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await loadDetail() }
                } label: {
                    if isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isLoading)
            }
        }
        .task {
            if detail == nil {
                await loadDetail()
            }
        }
        .task(id: shouldAutoRefresh) {
            guard shouldAutoRefresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled, shouldAutoRefresh else { break }
                await loadDetail(silent: true)
            }
        }
        .sheet(isPresented: $showReplySheet) {
            QuickReplySheet(
                agentTitle: agent.workspace.isEmpty ? agent.title : agent.workspace,
                isWorking: isWorking
            ) { text, steerNow in
                Task { await submitReply(text: text, steerNow: steerNow) }
            }
        }
        .confirmationDialog("中断当前运行？", isPresented: $showCancelConfirm, titleVisibility: .visible) {
            Button("确认中断", role: .destructive) {
                Task { await submitCancel() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: hasPendingPrompts ? 2 : 3.5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(stateColor)
                    .frame(width: 7.5, height: 7.5)
                Text(currentState.displayTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(stateColor)
                Spacer()
                Text(agent.kind == "chat" ? "Chat" : "CLI")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if !agent.repo.isEmpty {
                Text("\(agent.repo)\(agent.workspace.isEmpty ? "" : " · \(agent.workspace)")")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            if !agent.title.isEmpty {
                Text(WatchSnapshot.cleanInlineMarkdown(agent.title))
                    .font(.system(size: hasPendingPrompts ? 10 : 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(hasPendingPrompts ? 1 : 2)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, hasPendingPrompts ? 4.5 : 6.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var actionButtons: some View {
        VStack(spacing: 6) {
            if agent.supportsChatSend {
                Button {
                    showReplySheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("语音 / 快捷回复")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.blue.opacity(isSubmitting ? 0.5 : 1.0), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
            } else {
                Text("终端模式 Agent 仅支持在手表查看进展")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            if isWorking && agent.supportsChatSend {
                Button {
                    showCancelConfirm = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("中断当前回合")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
            }
        }
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("最近进展")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            if isLoading && detail == nil {
                ProgressView("同步进展…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            } else if let entries = detail?.entries, !entries.isEmpty {
                ForEach(entries) { entry in
                    TimelineBubble(entry: entry)
                }
            } else if !agent.lastSummary.isEmpty {
                TimelineBubble(entry: AgentMessageEntry(
                    id: "fallback-summary",
                    kind: .assistant,
                    text: agent.lastSummary
                ))
            } else {
                Text("暂无最近对话记录")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadDetail(silent: Bool = false) async {
        if !silent {
            isLoading = true
            errorMessage = nil
        }
        defer {
            if !silent {
                isLoading = false
            }
        }
        do {
            detail = try await store.fetchAgentDetail(hostId: agent.hostId, sessionId: agent.id)
            errorMessage = nil
        } catch {
            if !silent {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func submitPromptResponse(prompt: PendingPrompt, option: PromptOption) async {
        isSubmitting = true
        errorMessage = nil
        actionFeedback = nil
        defer { isSubmitting = false }
        do {
            actionFeedback = try await store.respondToPrompt(prompt, optionId: option.id)
            await loadDetail()
            await store.refresh(forceUsage: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submitReply(text: String, steerNow: Bool) async {
        isSubmitting = true
        errorMessage = nil
        actionFeedback = nil
        defer { isSubmitting = false }
        do {
            actionFeedback = try await store.sendMessage(
                hostId: agent.hostId,
                sessionId: agent.id,
                text: text,
                steerNow: steerNow,
                runtimeFence: detail?.runtimeFence
            )
            await loadDetail()
            await store.refresh(forceUsage: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submitCancel() async {
        isSubmitting = true
        errorMessage = nil
        actionFeedback = nil
        defer { isSubmitting = false }
        do {
            actionFeedback = try await store.cancelAgent(
                hostId: agent.hostId,
                sessionId: agent.id,
                runtimeFence: detail?.runtimeFence
            )
            await loadDetail()
            await store.refresh(forceUsage: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var stateColor: Color {
        switch currentState {
        case .needsInput: return .orange
        case .failed: return .red
        case .working: return .green
        case .done: return .blue
        case .stopped, .idle, .unknown: return .gray
        }
    }
}

private struct TimelineBubble: View {
    let entry: AgentMessageEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch entry.kind {
            case .tool:
                HStack(spacing: 4) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.teal)
                    Text(entry.text)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            case .user:
                Text("你")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.blue)
                Text(entry.text)
                    .font(.system(size: 11))
                    .lineLimit(4)
            case .assistant:
                Text(entry.text)
                    .font(.system(size: 11))
                    .lineLimit(6)
            case .status:
                Text(entry.text)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bubbleColor, in: RoundedRectangle(cornerRadius: 10))
    }

    private var bubbleColor: Color {
        switch entry.kind {
        case .user: return Color.blue.opacity(0.22)
        case .assistant: return Color.gray.opacity(0.22)
        case .tool: return Color.teal.opacity(0.14)
        case .status: return Color.gray.opacity(0.12)
        }
    }
}
