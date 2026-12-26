import OrcaCore
import SwiftUI

struct WorkspaceDetailView: View {
    let store: WatchSessionStore
    let workspace: WorkspaceSummary

    private var currentWorkspace: WorkspaceSummary {
        store.snapshot.worktrees.first(where: { $0.id == workspace.id }) ?? workspace
    }

    private var agents: [AgentSummary] {
        store.snapshot.agents(for: currentWorkspace)
    }

    var body: some View {
        List {
            headerSection

            if agents.isEmpty {
                Section("会话") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("当前无活跃会话")
                            .font(.system(size: 12, weight: .medium))
                        if !currentWorkspace.topSummary.isEmpty {
                            Text(WatchSnapshot.cleanInlineMarkdown(currentWorkspace.topSummary))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                Section("工作区会话 (\(agents.count))") {
                    ForEach(agents) { agent in
                        NavigationLink(value: WatchRoute.agentDetail(agent)) {
                            AgentRowCard(agent: agent, preferSessionTitle: true)
                        }
                        .listRowBackground(agent.effectiveState.needsAttention ? Color.orange.opacity(0.16) : nil)
                    }
                }
            }
        }
        .listSectionSpacing(.compact)
        .navigationTitle("工作区")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await store.refresh(forceUsage: false) }
                } label: {
                    if store.isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(store.isRefreshing)
            }
        }
    }

    private var headerSection: some View {
        let statusColor = WatchFormatting.workspaceStatusColor(currentWorkspace.workspaceStatus)
        return Section {
            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(stateColor)
                        .frame(width: 7.5, height: 7.5)
                    Text(currentWorkspace.state.displayTitle)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(stateColor)
                    Spacer()
                    if let statusLabel = currentWorkspace.workspaceStatusLabel {
                        Text(statusLabel)
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(statusColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(statusColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                Text(currentWorkspace.displayName)
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(2)

                if !currentWorkspace.repo.isEmpty {
                    Text(currentWorkspace.repo)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !currentWorkspace.branch.isEmpty {
                    Label(currentWorkspace.branch, systemImage: "arrow.triangle.branch")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if let comment = currentWorkspace.comment, !comment.isEmpty {
                    Text(WatchSnapshot.cleanInlineMarkdown(comment))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private var stateColor: Color {
        switch currentWorkspace.state {
        case .needsInput: return .orange
        case .failed: return .red
        case .working: return .green
        case .done: return .blue
        case .stopped, .idle, .unknown: return .gray
        }
    }
}
