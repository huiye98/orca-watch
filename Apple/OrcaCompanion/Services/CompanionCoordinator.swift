import Foundation
import Observation
import OrcaCore
import UIKit
import WatchConnectivity

@MainActor
@Observable
final class CompanionCoordinator: NSObject {
    static let shared = CompanionCoordinator()

    private(set) var hosts: [PairedHostProfile] = []
    private(set) var activeHostId: String?
    private(set) var snapshot: WatchSnapshot = .empty
    private(set) var isRefreshing = false
    private(set) var isPairing = false
    private(set) var isTestingConnection = false
    private(set) var lastErrorMessage: String?

    private(set) var activeTransportKind: ActiveTransportKind?
    private(set) var lastDiagnosticSummary: String?
    private(set) var lastDiagnosticAt: Date?

    private(set) var watchPaired = false
    private(set) var watchAppInstalled = false
    private(set) var watchReachable = false
    private(set) var lastWatchSyncAt: Date?

    private let store = KeychainHostStore()
    private let service = OrcaMobileService()
    private var wcSession: WCSession?

    override init() {
        super.init()
        loadSavedHosts()
        bindServiceUpdates()
        activateWatchConnectivity()
    }

    var activeHost: PairedHostProfile? {
        hosts.first { $0.id == activeHostId } ?? hosts.first
    }

    // MARK: - Pairing & Host Management

    func pair(rawCode: String) async -> Bool {
        isPairing = true
        lastErrorMessage = nil
        defer { isPairing = false }

        do {
            let offer = try PairingOffer.parse(rawCode)
            let outcome = try await service.verifyAndPairOffer(offer)
            let status = outcome.status
            let preferRelay = outcome.transportKind == .relay

            // Replace existing entry with same pinned host public key, or append new
            var updated = hosts
            let profile: PairedHostProfile
            if let existingIdx = updated.firstIndex(where: { $0.publicKeyB64 == offer.publicKeyB64 }) {
                var existing = updated[existingIdx]
                existing.name = status.machineName
                existing.endpoint = offer.endpoint
                existing.deviceToken = offer.deviceToken
                existing.pairedDeviceId = offer.pairedDeviceId ?? existing.pairedDeviceId
                existing.machineModel = status.machineModel
                existing.appVersion = status.appVersion
                existing.lastConnectedAt = Date()
                if !outcome.directEndpoints.isEmpty {
                    existing.directEndpoints = outcome.directEndpoints
                }
                if let relay = outcome.relay {
                    existing.relay = relay
                }
                existing.preferRelay = preferRelay
                updated[existingIdx] = existing
                profile = existing
            } else {
                profile = PairedHostProfile(
                    name: status.machineName,
                    endpoint: offer.endpoint,
                    deviceToken: offer.deviceToken,
                    publicKeyB64: offer.publicKeyB64,
                    pairedDeviceId: offer.pairedDeviceId,
                    machineModel: status.machineModel,
                    appVersion: status.appVersion,
                    lastConnectedAt: Date(),
                    directEndpoints: outcome.directEndpoints,
                    relay: outcome.relay,
                    preferRelay: preferRelay
                )
                updated.append(profile)
            }

            try store.saveHosts(updated)
            store.saveActiveHostId(profile.id)
            self.hosts = updated
            self.activeHostId = profile.id
            self.activeTransportKind = outcome.transportKind

            let relayNote = outcome.relay != nil ? "5G Relay 已就绪" : "仅局域网（Mac 未开启 Relay）"
            recordDiagnostic("配对成功 · \(outcome.transportKind.displayLabel) · \(relayNote)")

            await refreshSnapshot(forceUsageRefresh: true)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            recordDiagnostic("配对失败 · \(error.localizedDescription)")
            return false
        }
    }

    func selectHost(_ hostId: String) async {
        guard hosts.contains(where: { $0.id == hostId }) else { return }
        activeHostId = hostId
        store.saveActiveHostId(hostId)
        activeTransportKind = nil
        await service.disconnect()
        await refreshSnapshot(forceUsageRefresh: false)
    }

    func removeHost(_ hostId: String) async {
        let updated = hosts.filter { $0.id != hostId }
        do {
            try store.saveHosts(updated)
            hosts = updated
            if activeHostId == hostId {
                activeHostId = updated.first?.id
                store.saveActiveHostId(activeHostId)
                activeTransportKind = nil
                await service.disconnect()
            }
            if updated.isEmpty {
                snapshot = .empty
                lastDiagnosticSummary = nil
                lastDiagnosticAt = nil
                pushSnapshotToWatch(snapshot)
            } else {
                await refreshSnapshot(forceUsageRefresh: false)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Live Snapshot, Diagnostics & Actions

    func testConnection() async {
        guard let host = activeHost, !isTestingConnection else { return }
        isTestingConnection = true
        lastErrorMessage = nil
        defer { isTestingConnection = false }

        do {
            let result = try await service.testConnection(for: host)
            activeTransportKind = result.transportKind
            markHostConnected(host.id, status: result.status)
            recordDiagnostic("连接正常 · \(result.transportKind.displayLabel) · \(result.latencyMs)ms")
            await refreshSnapshot(forceUsageRefresh: false)
        } catch {
            lastErrorMessage = error.localizedDescription
            recordDiagnostic("连接失败 · \(error.localizedDescription)")
        }
    }

    @discardableResult
    func refreshSnapshot(forceUsageRefresh: Bool = false) async -> WatchSnapshot {
        guard let host = activeHost else {
            let empty = WatchSnapshot.empty
            snapshot = empty
            pushSnapshotToWatch(empty)
            return empty
        }

        isRefreshing = true
        lastErrorMessage = nil
        defer { isRefreshing = false }

        do {
            let fresh = try await service.fetchSnapshot(
                activeHost: host,
                allHosts: hosts,
                forceUsageRefresh: forceUsageRefresh
            )
            snapshot = fresh
            if let transport = fresh.transportKind {
                activeTransportKind = transport
            }
            markHostConnected(host.id, status: nil)
            let channelLabel = (fresh.transportKind ?? activeTransportKind)?.displayLabel ?? "直连"
            recordDiagnostic("同步成功 · \(channelLabel) · \(fresh.agents.count) 会话 / \(fresh.bots.count) Bots")
            pushSnapshotToWatch(fresh)
            return fresh
        } catch let rpcErr as OrcaRPCError {
            lastErrorMessage = rpcErr.localizedDescription
            recordDiagnostic("同步失败 · \(rpcErr.localizedDescription)")
            let connState: HostConnectionStatus
            if case .authenticationRejected = rpcErr {
                connState = .authError
            } else {
                connState = .disconnected
            }
            let degraded = WatchSnapshot.bounded(
                connectionStatus: connState,
                statusMessage: rpcErr.localizedDescription,
                activeHostId: host.id,
                hosts: hosts.map(\.watchDescriptor),
                agents: snapshot.agents,
                worktrees: snapshot.worktrees,
                bots: snapshot.bots,
                usage: snapshot.usage,
                transportKind: activeTransportKind
            )
            snapshot = degraded
            pushSnapshotToWatch(degraded)
            return degraded
        } catch {
            lastErrorMessage = error.localizedDescription
            recordDiagnostic("同步失败 · \(error.localizedDescription)")
            let degraded = WatchSnapshot.bounded(
                connectionStatus: .disconnected,
                statusMessage: error.localizedDescription,
                activeHostId: host.id,
                hosts: hosts.map(\.watchDescriptor),
                agents: snapshot.agents,
                worktrees: snapshot.worktrees,
                bots: snapshot.bots,
                usage: snapshot.usage,
                transportKind: activeTransportKind
            )
            snapshot = degraded
            pushSnapshotToWatch(degraded)
            return degraded
        }
    }

    // MARK: - Watch Command Handling

    func handleWatchCommand(_ command: WatchCommand) async -> WatchCommandReply {
        // Reload from Keychain in case iPhone was woken from cold background launch
        if hosts.isEmpty {
            loadSavedHosts()
        }

        switch command {
        case .refreshSnapshot(let forceUsage):
            let snap = await refreshSnapshot(forceUsageRefresh: forceUsage)
            return .snapshot(snap)

        case .selectHost(let hostId):
            await selectHost(hostId)
            return .snapshot(snapshot)

        case .fetchAgentDetail(let hostId, let sessionId, let limit):
            guard let host = resolveHost(hostId) else {
                return .failure(message: "未找到已配对的 Mac 主机")
            }
            do {
                let detail = try await service.fetchAgentDetail(host: host, sessionId: sessionId, limit: limit)
                return .agentDetail(detail)
            } catch {
                return .failure(message: error.localizedDescription)
            }

        case .fetchBotDetail(let hostId, let botId):
            guard let host = resolveHost(hostId) else {
                return .failure(message: "未找到已配对的 Mac 主机")
            }
            do {
                let detail = try await service.fetchBotDetail(host: host, botId: botId)
                return .botDetail(detail)
            } catch {
                return .failure(message: error.localizedDescription)
            }

        case .sendMessage(let hostId, let sessionId, let text, let steerNow, let runtimeFence, let key):
            guard let host = resolveHost(hostId) else {
                return .failure(message: "未找到已配对的 Mac 主机")
            }
            do {
                try await service.sendMessage(
                    host: host,
                    sessionId: sessionId,
                    text: text,
                    steerNow: steerNow,
                    runtimeFence: runtimeFence,
                    idempotencyKey: key
                )
                return .actionAck(ok: true, message: steerNow ? "已插话发送" : "已发送")
            } catch {
                return .failure(message: error.localizedDescription)
            }

        case .respondToPrompt(
            let hostId, let sessionId, let itemId, let revision,
            let fence, let kind, let optionId, let feedback, let key
        ):
            guard let host = resolveHost(hostId) else {
                return .failure(message: "未找到已配对的 Mac 主机")
            }
            do {
                try await service.respondToPrompt(
                    host: host,
                    sessionId: sessionId,
                    itemId: itemId,
                    expectedRevision: revision,
                    runtimeFence: fence,
                    promptKind: kind,
                    optionId: optionId,
                    feedback: feedback,
                    idempotencyKey: key
                )
                return .actionAck(ok: true, message: "已提交操作")
            } catch {
                return .failure(message: error.localizedDescription)
            }

        case .cancelAgent(let hostId, let sessionId, let fence, let key):
            guard let host = resolveHost(hostId) else {
                return .failure(message: "未找到已配对的 Mac 主机")
            }
            do {
                try await service.cancelAgent(
                    host: host,
                    sessionId: sessionId,
                    runtimeFence: fence,
                    idempotencyKey: key
                )
                return .actionAck(ok: true, message: "已请求中断")
            } catch {
                return .failure(message: error.localizedDescription)
            }
        }
    }

    // MARK: - Private Helpers

    private func bindServiceUpdates() {
        Task { [weak self] in
            guard let self else { return }
            await self.service.setConnectionUpdateHandler { [weak self] update in
                Task { @MainActor [weak self] in
                    self?.applyConnectionUpdate(update)
                }
            }
        }
    }

    private func applyConnectionUpdate(_ update: HostConnectionUpdate) {
        if update.hostId == activeHost?.id {
            activeTransportKind = update.transportKind
        }
        guard let idx = hosts.firstIndex(where: { $0.id == update.hostId }) else { return }
        var changed = false
        if hosts[idx].preferRelay != update.preferRelay {
            hosts[idx].preferRelay = update.preferRelay
            changed = true
        }
        if let endpoints = update.directEndpoints, !endpoints.isEmpty, hosts[idx].directEndpoints != endpoints {
            hosts[idx].directEndpoints = endpoints
            changed = true
        }
        if let relay = update.relay, hosts[idx].relay != relay {
            hosts[idx].relay = relay
            changed = true
        }
        if changed {
            try? store.saveHosts(hosts)
        }
    }

    private func recordDiagnostic(_ summary: String) {
        lastDiagnosticSummary = summary
        lastDiagnosticAt = Date()
    }

    private func loadSavedHosts() {
        hosts = store.loadHosts()
        let savedActive = store.loadActiveHostId()
        if let savedActive, hosts.contains(where: { $0.id == savedActive }) {
            activeHostId = savedActive
        } else {
            activeHostId = hosts.first?.id
        }
        if hosts.isEmpty {
            snapshot = .empty
        } else {
            snapshot = WatchSnapshot(
                connectionStatus: .connecting,
                statusMessage: "准备连接 Mac Orca…",
                activeHostId: activeHostId,
                hosts: hosts.map(\.watchDescriptor)
            )
        }
    }

    private func resolveHost(_ hostId: String) -> PairedHostProfile? {
        hosts.first(where: { $0.id == hostId }) ?? activeHost
    }

    private func markHostConnected(_ hostId: String, status: HostStatusInfo?) {
        if let idx = hosts.firstIndex(where: { $0.id == hostId }) {
            hosts[idx].lastConnectedAt = Date()
            if let status {
                hosts[idx].name = status.machineName
                hosts[idx].appVersion = status.appVersion ?? hosts[idx].appVersion
                hosts[idx].machineModel = status.machineModel ?? hosts[idx].machineModel
            }
            try? store.saveHosts(hosts)
        }
    }

    private func activateWatchConnectivity() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        self.wcSession = session
        updateWatchState(session)
    }

    private func updateWatchState(paired: Bool, installed: Bool, reachable: Bool) {
        watchPaired = paired
        watchAppInstalled = installed
        watchReachable = reachable
    }

    private func updateWatchState(_ session: WCSession) {
        updateWatchState(
            paired: session.isPaired,
            installed: session.isWatchAppInstalled,
            reachable: session.isReachable
        )
    }

    func pushSnapshotToWatch(_ snap: WatchSnapshot) {
        guard let session = wcSession, session.activationState == .activated, session.isPaired else {
            return
        }
        guard let context = try? WatchWireCodec.encodeSnapshotContext(snap) else { return }
        do {
            try session.updateApplicationContext(context)
            lastWatchSyncAt = Date()
        } catch {
            // Non-fatal: Watch will pull fresh state on next wrist raise
        }
    }
}

private final class SendableReplyBox: @unchecked Sendable {
    let reply: ([String: Any]) -> Void
    init(_ reply: @escaping ([String: Any]) -> Void) { self.reply = reply }
}

// MARK: - WCSessionDelegate

extension CompanionCoordinator: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            updateWatchState(paired: paired, installed: installed, reachable: reachable)
            if activationState == .activated {
                pushSnapshotToWatch(snapshot)
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            updateWatchState(paired: paired, installed: installed, reachable: reachable)
        }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            updateWatchState(paired: paired, installed: installed, reachable: reachable)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            updateWatchState(paired: paired, installed: installed, reachable: reachable)
            if reachable {
                pushSnapshotToWatch(snapshot)
            }
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        guard let command = try? WatchWireCodec.decodeCommand(from: message) else {
            let errPayload = (try? WatchWireCodec.encodeReply(.failure(message: "无法解析手表指令"))) ?? [:]
            replyHandler(errPayload)
            return
        }

        let box = SendableReplyBox(replyHandler)
        Task { @MainActor in
            var bgTaskId: UIBackgroundTaskIdentifier = .invalid
            let endBackgroundTask: @MainActor () -> Void = {
                if bgTaskId != .invalid {
                    let current = bgTaskId
                    bgTaskId = .invalid
                    UIApplication.shared.endBackgroundTask(current)
                }
            }
            bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "OrcaWatchCommand") {
                Task { @MainActor in
                    endBackgroundTask()
                }
            }
            defer {
                endBackgroundTask()
            }

            let reply = await handleWatchCommand(command)
            let encoded = (try? WatchWireCodec.encodeReply(reply)) ?? [:]
            box.reply(encoded)
        }
    }
}
