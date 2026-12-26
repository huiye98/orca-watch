import Foundation
import Observation
import OrcaCore
import WatchConnectivity

@MainActor
@Observable
final class CompanionCoordinator: NSObject {
    private(set) var hosts: [PairedHostProfile] = []
    private(set) var activeHostId: String?
    private(set) var snapshot: WatchSnapshot = .empty
    private(set) var isRefreshing = false
    private(set) var isPairing = false
    private(set) var lastErrorMessage: String?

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
            let status = try await service.verifyPairingOffer(offer)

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
                    lastConnectedAt: Date()
                )
                updated.append(profile)
            }

            try store.saveHosts(updated)
            store.saveActiveHostId(profile.id)
            self.hosts = updated
            self.activeHostId = profile.id

            await refreshSnapshot(forceUsageRefresh: true)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    func selectHost(_ hostId: String) async {
        guard hosts.contains(where: { $0.id == hostId }) else { return }
        activeHostId = hostId
        store.saveActiveHostId(hostId)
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
                await service.disconnect()
            }
            if updated.isEmpty {
                snapshot = .empty
                pushSnapshotToWatch(snapshot)
            } else {
                await refreshSnapshot(forceUsageRefresh: false)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Live Snapshot & Actions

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
            markHostConnected(host.id)
            pushSnapshotToWatch(fresh)
            return fresh
        } catch let rpcErr as OrcaRPCError {
            lastErrorMessage = rpcErr.localizedDescription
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
                usage: snapshot.usage
            )
            snapshot = degraded
            pushSnapshotToWatch(degraded)
            return degraded
        } catch {
            lastErrorMessage = error.localizedDescription
            let degraded = WatchSnapshot.bounded(
                connectionStatus: .disconnected,
                statusMessage: error.localizedDescription,
                activeHostId: host.id,
                hosts: hosts.map(\.watchDescriptor),
                agents: snapshot.agents,
                worktrees: snapshot.worktrees,
                bots: snapshot.bots,
                usage: snapshot.usage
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

        case .sendMessage(let hostId, let sessionId, let text, let steerNow, let key):
            guard let host = resolveHost(hostId) else {
                return .failure(message: "未找到已配对的 Mac 主机")
            }
            do {
                try await service.sendMessage(
                    host: host,
                    sessionId: sessionId,
                    text: text,
                    steerNow: steerNow,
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

    private func markHostConnected(_ hostId: String) {
        if let idx = hosts.firstIndex(where: { $0.id == hostId }) {
            hosts[idx].lastConnectedAt = Date()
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
            let reply = await handleWatchCommand(command)
            let encoded = (try? WatchWireCodec.encodeReply(reply)) ?? [:]
            box.reply(encoded)
        }
    }
}
