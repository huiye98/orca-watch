import Foundation

public enum OrcaRPCError: Error, LocalizedError, Sendable {
    case invalidEndpoint(String)
    case notConnected
    case connectionClosed(String)
    case handshakeTimeout
    case requestTimeout(String)
    case authenticationRejected(String?)
    case rpcFailure(code: String, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let ep):
            return "无效的 Orca 连接地址：\(ep)"
        case .notConnected:
            return "尚未连接到 Mac Orca"
        case .connectionClosed(let reason):
            return "与 Mac Orca 的连接已断开：\(reason)"
        case .handshakeTimeout:
            return "连接 Mac Orca 超时，请确认电脑与手机在同一网络（或已开启 Tailscale）"
        case .requestTimeout(let method):
            return "请求 \(method) 超时"
        case .authenticationRejected(let code):
            return code.map { "配对认证被拒绝（\($0)），请重新扫描二维码" } ?? "配对认证被拒绝，请重新扫描二维码"
        case .rpcFailure(let code, let message):
            return "Orca 返回错误 [\(code)]：\(message)"
        case .invalidResponse:
            return "无法解析 Orca 返回数据"
        }
    }
}

/// Encrypted WebSocket JSON-RPC client speaking Orca's native Mobile E2EE v2 (`aes-256-gcm`) protocol.
public actor OrcaRPCClient {
    public let endpoint: String
    public let deviceToken: String
    public let serverPublicKeyB64: String

    private let urlSession: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var e2eeSession: OrcaE2EEv2Session?
    private var receiveLoopTask: Task<Void, Never>?
    private var isAuthenticated = false

    private var pendingRequests: [String: CheckedContinuation<JSONValue, Error>] = [:]
    private var eventHandler: (@Sendable (JSONValue) -> Void)?

    public init(
        endpoint: String,
        deviceToken: String,
        serverPublicKeyB64: String,
        urlSession: URLSession? = nil
    ) {
        self.endpoint = endpoint
        self.deviceToken = deviceToken
        self.serverPublicKeyB64 = serverPublicKeyB64
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let config = URLSessionConfiguration.default
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            self.urlSession = URLSession(configuration: config)
        }
    }

    public var connected: Bool {
        isAuthenticated && webSocketTask != nil
    }

    public func setEventHandler(_ handler: (@Sendable (JSONValue) -> Void)?) {
        self.eventHandler = handler
    }

    /// Establishes the WebSocket, performs E2EE v2 (`aes-256-gcm`) handshake and token authentication.
    public func connect(timeoutSeconds: TimeInterval = 10) async throws {
        if isAuthenticated, webSocketTask != nil {
            return
        }
        await disconnect()

        guard let url = URL(string: endpoint) else {
            throw OrcaRPCError.invalidEndpoint(endpoint)
        }

        let e2ee = try OrcaE2EEv2Session(
            desktopPublicKeyB64: serverPublicKeyB64,
            transport: .direct
        )
        self.e2eeSession = e2ee

        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        let ws = urlSession.webSocketTask(with: request)
        ws.maximumMessageSize = 16 * 1024 * 1024
        self.webSocketTask = ws
        ws.resume()

        do {
            // Step 1: Send plaintext e2ee_hello (v2, aes-256-gcm)
            try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                try await ws.send(.string(e2ee.helloText()))
            }

            // Step 2: Receive plaintext e2ee_ready
            let readyMsg = try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                try await ws.receive()
            }
            let readyText: String
            switch readyMsg {
            case .string(let s):
                readyText = s
            case .data(let d):
                guard let s = String(data: d, encoding: .utf8) else {
                    throw OrcaE2EEError.unexpectedReady
                }
                readyText = s
            @unknown default:
                throw OrcaE2EEError.unexpectedReady
            }
            try e2ee.acceptReadyText(readyText)

            // Step 3: Send sealed e2ee_auth (counter 0)
            let sealedAuth = try e2ee.sealTokenAuth(deviceToken: deviceToken)
            try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                try await ws.send(.string(sealedAuth))
            }

            // Step 4: Receive sealed e2ee_authenticated (counter 0)
            let authReplyMsg = try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                try await ws.receive()
            }
            let authPlaintext = try decryptMessage(authReplyMsg, with: e2ee)
            switch e2ee.classifyAuthReply(authPlaintext) {
            case .authenticated:
                break
            case .rejected(_, let code):
                throw OrcaRPCError.authenticationRejected(code)
            case .invalid:
                throw OrcaRPCError.authenticationRejected("invalid_reply")
            }

            self.isAuthenticated = true
            self.receiveLoopTask = Task { [weak self] in
                await self?.runReceiveLoop(ws: ws, e2ee: e2ee)
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    /// Sends one authenticated JSON-RPC call over the E2EE v2 channel and awaits its result.
    public func call(
        method: String,
        params: [String: JSONValue]? = nil,
        timeoutSeconds: TimeInterval = 12
    ) async throws -> JSONValue {
        if !isAuthenticated || webSocketTask == nil {
            try await connect()
        }
        guard let ws = webSocketTask, let e2ee = e2eeSession, isAuthenticated else {
            throw OrcaRPCError.notConnected
        }

        let reqId = UUID().uuidString
        var envelope: [String: JSONValue] = [
            "id": .string(reqId),
            "method": .string(method)
        ]
        if let params {
            envelope["params"] = .object(params)
        }
        let wireJSON = CanonicalJSON.encode(.object(envelope))
        let sealedFrame = try e2ee.sealText(wireJSON)

        return try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask { [weak self] in
                guard let self else { throw OrcaRPCError.notConnected }
                return try await self.sendAndAwait(reqId: reqId, sealedFrame: sealedFrame, ws: ws)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                throw OrcaRPCError.requestTimeout(method)
            }
            do {
                guard let first = try await group.next() else {
                    throw OrcaRPCError.invalidResponse
                }
                group.cancelAll()
                return first
            } catch {
                group.cancelAll()
                self.cancelPendingRequest(id: reqId, error: error)
                throw error
            }
        }
    }

    public func disconnect() async {
        isAuthenticated = false
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        e2eeSession = nil

        let pending = pendingRequests
        pendingRequests.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: OrcaRPCError.connectionClosed("closed"))
        }
    }

    // MARK: - Internal

    private func sendAndAwait(
        reqId: String,
        sealedFrame: String,
        ws: URLSessionWebSocketTask
    ) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { continuation in
            pendingRequests[reqId] = continuation
            Task {
                do {
                    try await ws.send(.string(sealedFrame))
                } catch {
                    self.failPendingRequest(id: reqId, error: OrcaRPCError.connectionClosed(error.localizedDescription))
                }
            }
        }
    }

    private func cancelPendingRequest(id: String, error: Error) {
        if let cont = pendingRequests.removeValue(forKey: id) {
            cont.resume(throwing: error)
        }
    }

    private func failPendingRequest(id: String, error: Error) {
        if let cont = pendingRequests.removeValue(forKey: id) {
            cont.resume(throwing: error)
        }
    }

    private func runReceiveLoop(ws: URLSessionWebSocketTask, e2ee: OrcaE2EEv2Session) async {
        while !Task.isCancelled {
            do {
                let message = try await ws.receive()
                let plaintext = try decryptMessage(message, with: e2ee)
                handleInboundPlaintext(plaintext)
            } catch {
                let reason = error.localizedDescription
                self.isAuthenticated = false
                self.webSocketTask = nil
                self.e2eeSession = nil
                let pending = self.pendingRequests
                self.pendingRequests.removeAll()
                for (_, cont) in pending {
                    cont.resume(throwing: OrcaRPCError.connectionClosed(reason))
                }
                return
            }
        }
    }

    private func decryptMessage(
        _ message: URLSessionWebSocketTask.Message,
        with e2ee: OrcaE2EEv2Session
    ) throws -> String {
        switch message {
        case .string(let b64):
            return try e2ee.openText(b64)
        case .data(let raw):
            let plainBytes = try e2ee.openBinary(raw)
            if let inflated = try OrcaCompressedFrame.inflateIfCompressed(plainBytes) {
                switch inflated {
                case .text(let s): return s
                case .binary: return ""
                }
            }
            return String(data: plainBytes, encoding: .utf8) ?? ""
        @unknown default:
            throw OrcaE2EEError.decryptionFailed
        }
    }

    private func handleInboundPlaintext(_ plaintext: String) {
        guard !plaintext.isEmpty,
              let data = plaintext.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return
        }

        if let id = json["id"]?.stringValue,
           let ok = json["ok"]?.boolValue,
           let cont = pendingRequests.removeValue(forKey: id) {
            if ok {
                cont.resume(returning: json["result"] ?? .null)
            } else {
                let code = json["error"]?["code"]?.stringValue ?? "rpc_error"
                let msg = json["error"]?["message"]?.stringValue ?? "Unknown RPC error"
                cont.resume(throwing: OrcaRPCError.rpcFailure(code: code, message: msg))
            }
            return
        }

        // Unsolicited push event / subscription notification
        eventHandler?(json)
    }
}

private func withTimeout<T: Sendable>(
    seconds: TimeInterval,
    timeoutError: Error,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw timeoutError
        }
        guard let result = try await group.next() else {
            throw timeoutError
        }
        group.cancelAll()
        return result
    }
}
