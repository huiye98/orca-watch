import OrcaCore
import SwiftUI
import WatchKit

struct AgentListView: View {
    enum ViewMode: String {
        case sessions
        case workspaces
    }

    let store: WatchSessionStore
    @State private var showHostPicker = false
    @State private var viewMode: ViewMode = Self.initialViewMode()

    private var attentionAgents: [AgentSummary] {
        store.snapshot.agents.filter { $0.effectiveState.needsAttention }
    }

    private var runningAgents: [AgentSummary] {
        store.snapshot.agents.filter { $0.effectiveState == .working }
    }

    private var otherAgents: [AgentSummary] {
        store.snapshot.agents.filter { !$0.effectiveState.needsAttention && $0.effectiveState != .working }
    }

    private var visibleWorktrees: [WorkspaceSummary] {
        let nonBot = store.snapshot.worktrees.filter { !$0.isBotHome }
        return nonBot.isEmpty ? store.snapshot.worktrees : nonBot
    }

    private var activeWorktrees: [WorkspaceSummary] {
        visibleWorktrees.filter(\.isActiveWorkspace)
    }

    private var remainingWorktrees: [WorkspaceSummary] {
        visibleWorktrees.filter { !$0.isActiveWorkspace }
    }

    var body: some View {
        List {
            topControlSection

            if let banner = store.lastBannerMessage {
                Section {
                    Text(banner)
                        .font(.system(size: 10.5))
                        .foregroundStyle(store.isErrorBanner ? .red : .secondary)
                }
            }

            if store.snapshot.connectionStatus == .unpaired {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("尚未绑定 Mac", systemImage: "iphone.and.arrow.forward")
                            .font(.footnote.weight(.semibold))
                        Text("打开 iPhone 上的「Orca Watch」伴侣 App，扫描 Mac Orca 二维码即可同步。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else if viewMode == .sessions {
                sessionsContent
            } else {
                workspacesContent
            }

            freshnessFooter
        }
        .listSectionSpacing(.compact)
        .sheet(isPresented: $showHostPicker) {
            hostPickerSheet
        }
    }

    // MARK: - Sessions View

    @ViewBuilder
    private var sessionsContent: some View {
        if store.snapshot.agents.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text("当前没有活跃 Agent")
                        .font(.footnote.weight(.medium))
                    Text(store.snapshot.statusMessage ?? "下拉或点击刷新按钮同步最新列表")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        } else {
            if !attentionAgents.isEmpty {
                Section("待处理 (\(attentionAgents.count))") {
                    ForEach(attentionAgents) { agent in
                        NavigationLink(value: WatchRoute.agentDetail(agent)) {
                            AgentRowCard(agent: agent)
                        }
                        .listRowBackground(Color.orange.opacity(0.18))
                    }
                }
            }

            if !runningAgents.isEmpty {
                Section("运行中 (\(runningAgents.count))") {
                    ForEach(runningAgents) { agent in
                        NavigationLink(value: WatchRoute.agentDetail(agent)) {
                            AgentRowCard(agent: agent)
                        }
                    }
                }
            }

            if !otherAgents.isEmpty {
                Section("最近 (\(otherAgents.count))") {
                    ForEach(otherAgents) { agent in
                        NavigationLink(value: WatchRoute.agentDetail(agent)) {
                            AgentRowCard(agent: agent)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Workspaces View

    @ViewBuilder
    private var workspacesContent: some View {
        if visibleWorktrees.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text("暂无工作区")
                        .font(.footnote.weight(.medium))
                    Text("点击右上角刷新同步最新工作区列表")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        } else {
            if !activeWorktrees.isEmpty {
                Section("活跃工作区 (\(activeWorktrees.count))") {
                    ForEach(activeWorktrees) { workspace in
                        workspaceLink(for: workspace)
                            .listRowBackground(
                                workspace.attentionAgentCount > 0 || workspace.state.needsAttention
                                    ? Color.orange.opacity(0.16)
                                    : nil
                            )
                    }
                }
            }

            if !remainingWorktrees.isEmpty {
                Section(activeWorktrees.isEmpty ? "全部工作区 (\(remainingWorktrees.count))" : "其他工作区 (\(remainingWorktrees.count))") {
                    ForEach(remainingWorktrees) { workspace in
                        workspaceLink(for: workspace)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func workspaceLink(for workspace: WorkspaceSummary) -> some View {
        let matched = store.snapshot.agents(for: workspace)
        if matched.count == 1, let singleAgent = matched.first {
            NavigationLink(value: WatchRoute.agentDetail(singleAgent)) {
                WorkspaceRowCard(workspace: workspace)
            }
        } else {
            NavigationLink(value: WatchRoute.workspaceDetail(workspace)) {
                WorkspaceRowCard(workspace: workspace)
            }
        }
    }

    // MARK: - Header & Mode Toggle

    private var topControlSection: some View {
        Section {
            VStack(spacing: 5) {
                Button {
                    if store.snapshot.hosts.count > 1 {
                        showHostPicker = true
                    } else {
                        Task { await store.refresh(forceUsage: false) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(connectionDotColor)
                            .frame(width: 6.5, height: 6.5)
                        Text(compactHostStatusLine)
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .layoutPriority(1)
                        Spacer(minLength: 3)
                        if let badge = hostFreshnessBadge {
                            Text(badge.text)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(badge.color)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if store.snapshot.hosts.count > 1 {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.11), in: Capsule())
                }
                .buttonStyle(.plain)

                if store.snapshot.connectionStatus != .unpaired {
                    HStack(spacing: 2) {
                        modeSegmentButton(title: "会话", mode: .sessions)
                        modeSegmentButton(title: "工作区", mode: .workspaces)
                    }
                    .padding(2)
                    .background(Color.white.opacity(0.12), in: Capsule())
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        }
    }

    private func modeSegmentButton(title: String, mode: ViewMode) -> some View {
        let selected = viewMode == mode
        return Button {
            guard viewMode != mode else { return }
            WKInterfaceDevice.current().play(.click)
            withAnimation(.easeInOut(duration: 0.16)) {
                viewMode = mode
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(selected ? .white : .secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3.5)
                .background(selected ? Color.blue : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var freshnessFooter: some View {
        Section {
            HStack {
                Text(store.isPhoneReachable ? "iPhone 在线" : "缓存模式")
                    .foregroundStyle(store.isPhoneReachable ? .green : .orange)
                Spacer()
                Text(WatchFormatting.freshnessLabel(from: store.snapshot.generatedAtDate))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 10))
            .listRowBackground(Color.clear)
        }
    }

    private var hostPickerSheet: some View {
        List(store.snapshot.hosts) { host in
            Button {
                showHostPicker = false
                Task { await store.selectHost(host.id) }
            } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(host.name)
                            .font(.footnote.weight(.medium))
                        Text(host.endpointLabel)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if host.id == store.snapshot.activeHostId {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.blue)
                    }
                }
            }
        }
    }

    private var connectionDotColor: Color {
        switch store.snapshot.connectionStatus {
        case .connected:
            if !store.isPhoneReachable { return .orange }
            return store.isStale ? .yellow : .green
        case .connecting: return .orange
        case .authError: return .red
        case .disconnected, .unpaired: return .gray
        }
    }

    private var hostFreshnessBadge: (text: String, color: Color)? {
        guard store.snapshot.connectionStatus == .connected else { return nil }
        if !store.isPhoneReachable {
            return ("缓存", .orange)
        }
        if store.isStale {
            let compact = WatchFormatting.compactRelativeTime(from: store.snapshot.generatedAtDate)
            let label = compact == "刚刚" ? "缓存" : "\(compact)前"
            return (label, .yellow)
        }
        return nil
    }

    private var compactHostStatusLine: String {
        let hostName = store.snapshot.activeHost?.name ?? "Orca"
        if store.snapshot.connectionStatus != .connected {
            return "\(hostName) · \(store.snapshot.connectionStatus.displayLabel)"
        }
        if viewMode == .workspaces {
            let activeCount = activeWorktrees.count
            let total = visibleWorktrees.count
            if activeCount > 0 {
                return "\(hostName) · \(activeCount)/\(total) 活跃"
            }
            return "\(hostName) · \(total) 工作区"
        }
        let att = store.snapshot.needsAttentionCount
        let run = store.snapshot.workingCount
        if att > 0 && run > 0 {
            return "\(hostName) · \(att)待处理 \(run)运行"
        }
        if att > 0 {
            return "\(hostName) · \(att) 待处理"
        }
        if run > 0 {
            return "\(hostName) · \(run) 运行中"
        }
        return "\(hostName) · \(store.snapshot.agents.count) 会话"
    }

    private static func initialViewMode() -> ViewMode {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["ORCA_WATCH_AGENT_MODE"]?.lowercased(),
           let mode = ViewMode(rawValue: raw) {
            return mode
        }
        #endif
        return .sessions
    }
}

struct AgentRowCard: View {
    let agent: AgentSummary
    var preferSessionTitle: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(stateColor)
                    .frame(width: 7, height: 7)
                Text(headerTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(preferSessionTitle ? 0.92 : 1.0)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                Text(agent.compactEngineName)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Text(summaryText)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)

            HStack {
                Text(agent.effectiveState.displayTitle)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(stateColor)
                Spacer()
                Text(WatchFormatting.compactRelativeTime(from: agent.updatedAtDate))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 1.5)
    }

    private var headerTitle: String {
        if preferSessionTitle {
            let cleanedTitle = WatchSnapshot.cleanInlineMarkdown(agent.title)
            if !cleanedTitle.isEmpty {
                return cleanedTitle
            }
            return agent.engineDisplayName
        }
        if !agent.workspace.isEmpty { return agent.workspace }
        if !agent.repo.isEmpty { return agent.repo }
        return WatchSnapshot.cleanInlineMarkdown(agent.title)
    }

    private var summaryText: String {
        let raw = !agent.lastSummary.isEmpty ? agent.lastSummary : agent.title
        return WatchSnapshot.cleanInlineMarkdown(raw)
    }

    private var stateColor: Color {
        switch agent.effectiveState {
        case .needsInput: return .orange
        case .failed: return .red
        case .working: return .green
        case .done: return .blue
        case .stopped, .idle, .unknown: return .gray
        }
    }
}

private struct WorkspaceRowCard: View {
    let workspace: WorkspaceSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // Layer 1: Status dot + displayName (prioritized) + pin/unread + compact agent badge
            HStack(spacing: 4) {
                Circle()
                    .fill(stateColor)
                    .frame(width: 7, height: 7)
                Text(workspace.displayName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                if workspace.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.yellow)
                }
                if workspace.unread {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 5, height: 5)
                }
                Spacer(minLength: 4)
                if let badge = workspace.agentBadgeText {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(badgeBackground, in: Capsule())
                        .foregroundStyle(badgeForeground)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            // Layer 2: Repo + workspaceStatus short pill
            HStack(spacing: 5) {
                if !workspace.repo.isEmpty {
                    Text(workspace.repo)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if workspace.isFolderWorkspace {
                    Text("文件夹")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                if let statusLabel = workspace.workspaceStatusLabel {
                    Text(statusLabel)
                        .font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(statusPillColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(statusPillColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 0)
            }

            // Layer 3: Summary / branch + compact relative timestamp
            HStack(spacing: 4) {
                Text(bottomText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if workspace.lastActivityAtMs > 0 {
                    Text(WatchFormatting.compactRelativeTime(from: workspace.lastActivityDate))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.vertical, 1.5)
    }

    private var bottomText: String {
        if !workspace.topSummary.isEmpty { return workspace.topSummary }
        if !workspace.branch.isEmpty { return workspace.branch }
        if let comment = workspace.comment, !comment.isEmpty { return comment }
        return workspace.state.displayTitle
    }

    private var stateColor: Color {
        switch workspace.state {
        case .needsInput: return .orange
        case .failed: return .red
        case .working: return .green
        case .done: return .blue
        case .stopped, .idle, .unknown: return .gray
        }
    }

    private var statusPillColor: Color {
        WatchFormatting.workspaceStatusColor(workspace.workspaceStatus)
    }

    private var badgeBackground: Color {
        if workspace.attentionAgentCount > 0 { return Color.orange.opacity(0.24) }
        if workspace.workingAgentCount > 0 { return Color.green.opacity(0.22) }
        return Color.white.opacity(0.14)
    }

    private var badgeForeground: Color {
        if workspace.attentionAgentCount > 0 { return .orange }
        if workspace.workingAgentCount > 0 { return .green }
        return .secondary
    }
}
