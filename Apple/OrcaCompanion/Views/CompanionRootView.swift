import OrcaCore
import SwiftUI

struct CompanionRootView: View {
    let coordinator: CompanionCoordinator
    @State private var showPairSheet = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            List {
                statusSection
                watchSyncSection
                if !coordinator.snapshot.agents.isEmpty {
                    agentsPreviewSection
                }
                if !coordinator.snapshot.usage.activeQuotaProviders.isEmpty {
                    usagePreviewSection
                }
                hostsSection
            }
            .navigationTitle("Orca Watch")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await coordinator.refreshSnapshot(forceUsageRefresh: true) }
                    } label: {
                        if coordinator.isRefreshing {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(coordinator.activeHost == nil || coordinator.isRefreshing)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showPairSheet = true
                    } label: {
                        Label("绑定电脑", systemImage: "qrcode.viewfinder")
                    }
                }
            }
            .refreshable {
                await coordinator.refreshSnapshot(forceUsageRefresh: true)
            }
            .sheet(isPresented: $showPairSheet) {
                PairHostSheet(coordinator: coordinator)
            }
            .task {
                if coordinator.activeHost != nil {
                    await coordinator.refreshSnapshot(forceUsageRefresh: false)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active, coordinator.activeHost != nil {
                    Task { await coordinator.refreshSnapshot(forceUsageRefresh: false) }
                }
            }
        }
    }

    private var statusSection: some View {
        Section("Mac 连接状态") {
            if let host = coordinator.activeHost {
                HStack(spacing: 12) {
                    Circle()
                        .fill(statusColor(coordinator.snapshot.connectionStatus))
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(host.name)
                                .font(.headline)
                            if let transport = coordinator.activeTransportKind ?? coordinator.snapshot.transportKind {
                                transportBadge(transport)
                            }
                        }
                        Text("\(host.watchDescriptor.endpointLabel) · \(coordinator.snapshot.connectionStatus.displayLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let ver = host.appVersion {
                        Text("v\(ver)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Label("5G Cloud Relay", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.subheadline)
                    Spacer()
                    Text(relayReadinessText(for: host))
                        .font(.caption)
                        .foregroundStyle(isRelayReady(for: host) ? .green : .secondary)
                }

                Button {
                    Task { await coordinator.testConnection() }
                } label: {
                    HStack {
                        Label("测试连接", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if coordinator.isTestingConnection {
                            ProgressView()
                        }
                    }
                }
                .disabled(coordinator.isTestingConnection || coordinator.isRefreshing)

                if let diag = coordinator.lastDiagnosticSummary {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("最近诊断")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let at = coordinator.lastDiagnosticAt {
                                Text(at, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(diag)
                            .font(.caption)
                            .foregroundStyle(coordinator.lastErrorMessage != nil ? .red : .secondary)
                    }
                    .padding(.vertical, 2)
                } else if let err = coordinator.lastErrorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("尚未绑定 Mac 端 Orca")
                        .font(.headline)
                    Text("无需在 Mac 上安装任何额外软件。点击下方按钮扫描 Orca Desktop 中的 Settings → Mobile 二维码即可。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        showPairSheet = true
                    } label: {
                        Label("扫码绑定 Mac Orca", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder
    private func transportBadge(_ transport: ActiveTransportKind) -> some View {
        let color: Color = transport == .relay ? .indigo : .blue
        let icon = transport == .relay ? "antenna.radiowaves.left.and.right" : "wifi"
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
            Text(transport.displayLabel)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.14))
        .foregroundStyle(color)
        .clipShape(Capsule())
    }

    private func isRelayReady(for host: PairedHostProfile) -> Bool {
        guard let relay = host.relay else { return false }
        return !relay.isExpired()
    }

    private func relayReadinessText(for host: PairedHostProfile) -> String {
        guard let relay = host.relay else {
            return "未开通（Mac 开启 Relay 后自动同步）"
        }
        if relay.isExpired() {
            return "凭据已过期，请重扫二维码"
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let remainingDays = max(0, Int((relay.resumeExpiresAtMs - nowMs) / 86_400_000))
        return remainingDays > 0 ? "已就绪（余 \(remainingDays) 天）" : "已就绪"
    }

    private var watchSyncSection: some View {
        Section("Apple Watch 通道") {
            HStack {
                Label("Watch 连接", systemImage: "applewatch")
                Spacer()
                Text(watchStatusText)
                    .font(.subheadline)
                    .foregroundStyle(coordinator.watchReachable ? .green : .secondary)
            }
            if let synced = coordinator.lastWatchSyncAt {
                HStack {
                    Text("最近同步至手表")
                    Spacer()
                    Text(synced, style: .relative)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            }
            if coordinator.activeHost != nil {
                HStack {
                    Label("快照概览", systemImage: "square.stack.3d.up")
                    Spacer()
                    Text("\(coordinator.snapshot.agents.count) 会话 · \(coordinator.snapshot.worktrees.count) 工作区 · \(coordinator.snapshot.bots.count) Bots")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                coordinator.pushSnapshotToWatch(coordinator.snapshot)
            } label: {
                Label("立即同步快照到手表", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!coordinator.watchPaired)
        }
    }

    private var agentsPreviewSection: some View {
        Section("Agents（共 \(coordinator.snapshot.agents.count) 个）") {
            ForEach(coordinator.snapshot.agents.prefix(8)) { agent in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Circle()
                            .fill(agentStateColor(agent.effectiveState))
                            .frame(width: 8, height: 8)
                        Text(agent.repo.isEmpty ? agent.title : "\(agent.repo) · \(agent.workspace)")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Text(agent.effectiveState.displayTitle)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(agentStateColor(agent.effectiveState).opacity(0.15))
                            .foregroundStyle(agentStateColor(agent.effectiveState))
                            .clipShape(Capsule())
                    }
                    if !agent.lastSummary.isEmpty {
                        Text(agent.lastSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var usagePreviewSection: some View {
        Section("用量配额") {
            ForEach(coordinator.snapshot.usage.activeQuotaProviders) { provider in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(provider.displayName)
                            .font(.subheadline.weight(.semibold))
                        if let plan = provider.planType {
                            Text(plan)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(provider.windows.prefix(3)) { win in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(win.label)
                                    .font(.caption)
                                Spacer()
                                Text("\(Int(win.usedPercent.rounded()))%")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                if let reset = win.resetCountdownLabel() {
                                    Text("· \(reset)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            ProgressView(value: win.usedPercent, total: 100)
                                .tint(quotaColor(win.usedPercent))
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var hostsSection: some View {
        Section("已绑定的电脑") {
            if coordinator.hosts.isEmpty {
                Text("暂无已绑定电脑")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(coordinator.hosts) { host in
                    Button {
                        Task { await coordinator.selectHost(host.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(host.name)
                                    .foregroundStyle(.primary)
                                Text(host.watchDescriptor.endpointLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if host.id == coordinator.activeHost?.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            Task { await coordinator.removeHost(host.id) }
                        }
                    }
                }
            }
        }
    }

    private var watchStatusText: String {
        if !coordinator.watchPaired { return "未检测到已配对 Apple Watch" }
        if !coordinator.watchAppInstalled { return "Watch App 未安装" }
        return coordinator.watchReachable ? "实时在线" : "后台就绪（抬腕自动唤醒）"
    }

    private func statusColor(_ status: HostConnectionStatus) -> Color {
        switch status {
        case .connected: return .green
        case .connecting: return .orange
        case .authError: return .red
        case .disconnected, .unpaired: return .gray
        }
    }

    private func agentStateColor(_ state: AgentRunState) -> Color {
        switch state {
        case .needsInput: return .orange
        case .failed: return .red
        case .working: return .green
        case .done: return .blue
        case .stopped, .idle, .unknown: return .gray
        }
    }

    private func quotaColor(_ percent: Double) -> Color {
        if percent >= 90 { return .red }
        if percent >= 70 { return .orange }
        return .blue
    }
}
