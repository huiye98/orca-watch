import Foundation
import Observation
import OrcaCore
import WatchConnectivity
import WatchKit

/// Watch-side state store communicating exclusively over `WatchConnectivity` (`WCSession`)
/// with the companion iPhone app — zero direct networking on Apple Watch.
@MainActor
@Observable
final class WatchSessionStore: NSObject {
    private(set) var snapshot: WatchSnapshot = .empty
    private(set) var isRefreshing = false
    private(set) var isPhoneReachable = false
    private(set) var lastBannerMessage: String?
    private(set) var isErrorBanner = false

    private let cacheKey = "orca.watch.cachedSnapshot.v1"
    private var wcSession: WCSession?

    override init() {
        super.init()
        loadCachedSnapshot()
        activateSession()
    }

    var isStale: Bool {
        Date().timeIntervalSince(snapshot.generatedAtDate) > 120
    }

    // MARK: - Watch Commands -> iPhone Companion

    func refresh(forceUsage: Bool = false, userInitiated: Bool = true) async {
        guard !isRefreshing else { return }
        if !userInitiated && !isPhoneReachable {
            return
        }
        isRefreshing = true
        clearBanner()
        defer { isRefreshing = false }

        do {
            let reply = try await send(.refreshSnapshot(forceUsageRefresh: forceUsage))
            switch reply {
            case .snapshot(let fresh):
                applySnapshot(fresh)
                if userInitiated {
                    WKInterfaceDevice.current().play(.success)
                }
            case .failure(let msg):
                showBanner(msg, isError: true)
                if userInitiated {
                    WKInterfaceDevice.current().play(.failure)
                }
            default:
                break
            }
        } catch {
            if userInitiated {
                showBanner(error.localizedDescription, isError: true)
                WKInterfaceDevice.current().play(.failure)
            }
        }
    }

    func selectHost(_ hostId: String) async {
        isRefreshing = true
        clearBanner()
        defer { isRefreshing = false }

        do {
            let reply = try await send(.selectHost(hostId: hostId))
            if case .snapshot(let fresh) = reply {
                applySnapshot(fresh)
                WKInterfaceDevice.current().play(.click)
            } else if case .failure(let msg) = reply {
                showBanner(msg, isError: true)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func fetchAgentDetail(hostId: String, sessionId: String, limit: Int = 14) async throws -> AgentDetailPayload {
        let reply = try await send(.fetchAgentDetail(hostId: hostId, sessionId: sessionId, limit: limit))
        switch reply {
        case .agentDetail(let payload):
            return payload
        case .failure(let msg):
            throw WatchSyncError.companionError(msg)
        default:
            throw WatchSyncError.unexpectedReply
        }
    }

    func fetchBotDetail(hostId: String, botId: String) async throws -> BotDetailPayload {
        let reply = try await send(.fetchBotDetail(hostId: hostId, botId: botId))
        switch reply {
        case .botDetail(let payload):
            return payload
        case .failure(let msg):
            throw WatchSyncError.companionError(msg)
        default:
            throw WatchSyncError.unexpectedReply
        }
    }

    func sendMessage(
        hostId: String,
        sessionId: String,
        text: String,
        steerNow: Bool,
        runtimeFence: Int? = nil
    ) async throws -> String {
        let reply = try await send(.sendMessage(
            hostId: hostId,
            sessionId: sessionId,
            text: text,
            steerNow: steerNow,
            runtimeFence: runtimeFence,
            idempotencyKey: UUID().uuidString
        ))
        switch reply {
        case .actionAck(let ok, let msg):
            WKInterfaceDevice.current().play(ok ? .success : .failure)
            if !ok { throw WatchSyncError.companionError(msg) }
            return msg
        case .failure(let msg):
            WKInterfaceDevice.current().play(.failure)
            throw WatchSyncError.companionError(msg)
        default:
            throw WatchSyncError.unexpectedReply
        }
    }

    func respondToPrompt(_ prompt: PendingPrompt, optionId: String, feedback: String? = nil) async throws -> String {
        let reply = try await send(.respondToPrompt(
            hostId: prompt.hostId,
            sessionId: prompt.sessionId,
            itemId: prompt.itemId,
            expectedRevision: prompt.revision,
            runtimeFence: prompt.runtimeFence,
            promptKind: prompt.kind,
            optionId: optionId,
            feedback: feedback,
            idempotencyKey: UUID().uuidString
        ))
        switch reply {
        case .actionAck(let ok, let msg):
            WKInterfaceDevice.current().play(ok ? .success : .failure)
            if !ok { throw WatchSyncError.companionError(msg) }
            return msg
        case .failure(let msg):
            WKInterfaceDevice.current().play(.failure)
            throw WatchSyncError.companionError(msg)
        default:
            throw WatchSyncError.unexpectedReply
        }
    }

    func cancelAgent(hostId: String, sessionId: String, runtimeFence: Int?) async throws -> String {
        let reply = try await send(.cancelAgent(
            hostId: hostId,
            sessionId: sessionId,
            runtimeFence: runtimeFence,
            idempotencyKey: UUID().uuidString
        ))
        switch reply {
        case .actionAck(let ok, let msg):
            WKInterfaceDevice.current().play(ok ? .stop : .failure)
            if !ok { throw WatchSyncError.companionError(msg) }
            return msg
        case .failure(let msg):
            WKInterfaceDevice.current().play(.failure)
            throw WatchSyncError.companionError(msg)
        default:
            throw WatchSyncError.unexpectedReply
        }
    }

    // MARK: - WCSession Plumbing

    private func send(_ command: WatchCommand, timeoutSeconds: TimeInterval = 15.0) async throws -> WatchCommandReply {
        guard let session = wcSession else {
            throw WatchSyncError.sessionNotActivated
        }

        // Wait up to 2.0s during cold launch for WCSession activation to finish
        if session.activationState != .activated {
            let deadline = Date().addingTimeInterval(2.0)
            while session.activationState != .activated && Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Task.isCancelled {
                    throw CancellationError()
                }
            }
        }

        guard session.activationState == .activated else {
            throw WatchSyncError.sessionNotActivated
        }
        guard session.isReachable else {
            throw WatchSyncError.phoneUnreachable
        }

        let payload = try WatchWireCodec.encodeCommand(command)
        return try await withCheckedThrowingContinuation { continuation in
            let gate = OnceContinuationGate(continuation)

            let timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                if !Task.isCancelled {
                    gate.resume(throwing: WatchSyncError.timeout)
                }
            }

            session.sendMessage(
                payload,
                replyHandler: { replyDict in
                    timeoutTask.cancel()
                    do {
                        let decoded = try WatchWireCodec.decodeReply(from: replyDict)
                        gate.resume(returning: decoded)
                    } catch {
                        gate.resume(throwing: WatchSyncError.unexpectedReply)
                    }
                },
                errorHandler: { error in
                    timeoutTask.cancel()
                    gate.resume(throwing: WatchSyncError.transport(error.localizedDescription))
                }
            )
        }
    }

    private func activateSession() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        self.wcSession = session
        isPhoneReachable = session.isReachable
    }

    private func loadCachedSnapshot() {
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode(WatchSnapshot.self, from: data) {
            self.snapshot = decoded
        }
    }

    private func applySnapshot(_ fresh: WatchSnapshot) {
        self.snapshot = fresh
        if let data = try? JSONEncoder().encode(fresh) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }

    private func showBanner(_ message: String, isError: Bool) {
        lastBannerMessage = message
        isErrorBanner = isError
    }

    private func clearBanner() {
        lastBannerMessage = nil
        isErrorBanner = false
    }
}

private final class OnceContinuationGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}

enum WatchSyncError: Error, LocalizedError {
    case sessionNotActivated
    case phoneUnreachable
    case timeout
    case unexpectedReply
    case transport(String)
    case companionError(String)

    var errorDescription: String? {
        switch self {
        case .sessionNotActivated:
            return "正在初始化 iPhone 连接…"
        case .phoneUnreachable:
            return "未连接到 iPhone，请确保手机在附近"
        case .timeout:
            return "等待 iPhone 响应超时，请稍后重试"
        case .unexpectedReply:
            return "iPhone 返回了无效响应"
        case .transport(let msg):
            return "与 iPhone 通信失败：\(msg)"
        case .companionError(let msg):
            return msg
        }
    }
}

extension WatchSessionStore: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let reachable = session.isReachable
        let ctxSnap = WatchWireCodec.decodeSnapshotContext(from: session.receivedApplicationContext)
        Task { @MainActor in
            isPhoneReachable = reachable
            if let ctxSnap {
                applySnapshot(ctxSnap)
            }
            if activationState == .activated && reachable {
                await refresh(forceUsage: false, userInitiated: false)
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            isPhoneReachable = reachable
            if reachable {
                await refresh(forceUsage: false, userInitiated: false)
            }
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        guard let snap = WatchWireCodec.decodeSnapshotContext(from: applicationContext) else { return }
        Task { @MainActor in
            applySnapshot(snap)
        }
    }
}
