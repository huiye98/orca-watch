import Foundation

public enum RelayCredentialKind: String, Codable, Equatable, Sendable {
    case invite
    case resume
}

public enum OrcaConnectionTarget: Equatable, Sendable {
    case direct(endpoint: String)
    case relay(
        cellUrl: String,
        directorUrl: String,
        relayHostId: String,
        credential: String,
        expectedKind: RelayCredentialKind
    )

    public var transportKind: ActiveTransportKind {
        switch self {
        case .direct: return .direct
        case .relay: return .relay
        }
    }

    public var endpointDescription: String {
        switch self {
        case .direct(let endpoint):
            return endpoint
        case .relay(let cellUrl, _, _, _, _):
            return cellUrl
        }
    }
}

public enum OrcaRPCError: Error, LocalizedError, Sendable {
    case invalidEndpoint(String)
    case notConnected
    case connectionClosed(String)
    case handshakeTimeout
    case requestTimeout(String)
    case authenticationRejected(String?)
    case relayRejected(code: Int, message: String? = nil)
    case rpcFailure(code: String, message: String)
    case invalidResponse

    public var relayRejectionCode: Int? {
        if case .relayRejected(let code, _) = self { return code }
        return nil
    }

    public var isRelayMovableRejection: Bool {
        guard let code = relayRejectionCode else { return false }
        return code == 4404 || code == 4408 || code == 4409 || code == 4503
    }

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let ep):
            return "无效的 Orca 连接地址：\(ep)"
        case .notConnected:
            return "尚未连接到 Mac Orca"
        case .connectionClosed(let reason):
            return "与 Mac Orca 的连接已断开：\(reason)"
        case .handshakeTimeout:
            return "连接 Mac Orca 超时，请确认电脑在线或检查网络/Relay 状态"
        case .requestTimeout(let method):
            return "请求 \(method) 超时"
        case .authenticationRejected(let code):
            return code.map { "配对认证被拒绝（\($0)），请重新扫描二维码" } ?? "配对认证被拒绝，请重新扫描二维码"
        case .relayRejected(let code, let message):
            let suffix = message.flatMap { $0.isEmpty ? nil : "：\($0)" } ?? ""
            switch code {
            case 4401:
                return "Orca Relay 凭据已失效（4401）\(suffix)，请重新扫描二维码"
            case 4404, 4409:
                return "Mac Orca 当前不在线或节点已迁移（\(code)）\(suffix)"
            case 4408, 4503:
                return "Orca Relay 节点暂不可用（\(code)）\(suffix)"
            default:
                return "Orca Relay 拒绝连接（\(code)）\(suffix)"
            }
        case .rpcFailure(let code, let message):
            return "Orca 返回错误 [\(code)]：\(message)"
        case .invalidResponse:
            return "无法解析 Orca 返回数据"
        }
    }
}

/// Encrypted WebSocket JSON-RPC client speaking Orca's native Mobile E2EE v2 (`aes-256-gcm`) protocol
/// over either Direct LAN/Tailnet WebSocket or Orca Cloud Relay (`wss://.../v1/connect/<relayHostId>`).
public actor OrcaRPCClient {
    public let target: OrcaConnectionTarget
    public let endpoint: String
    public let deviceToken: String
    public let serverPublicKeyB64: String

    private let urlSession: URLSession
    private let ownsURLSession: Bool
    private var webSocketTask: URLSessionWebSocketTask?
    private var e2eeSession: OrcaE2EEv2Session?
    private var receiveLoopTask: Task<Void, Never>?
    private var connectingTask: Task<Void, Error>?
    private var connectGeneration: UInt64 = 0
    private var isAuthenticated = false

    private var pendingRequests: [String: CheckedContinuation<JSONValue, Error>] = [:]
    private var eventHandler: (@Sendable (JSONValue) -> Void)?

    public init(
        target: OrcaConnectionTarget,
        deviceToken: String,
        serverPublicKeyB64: String,
        urlSession: URLSession? = nil
    ) {
        self.target = target
        self.endpoint = target.endpointDescription
        self.deviceToken = deviceToken
        self.serverPublicKeyB64 = serverPublicKeyB64
        if let urlSession {
            self.urlSession = urlSession
            self.ownsURLSession = false
        } else {
            let config = URLSessionConfiguration.default
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            self.urlSession = URLSession(configuration: config)
            self.ownsURLSession = true
        }
    }

    public init(
        endpoint: String,
        deviceToken: String,
        serverPublicKeyB64: String,
        urlSession: URLSession? = nil
    ) {
        self.init(
            target: .direct(endpoint: endpoint),
            deviceToken: deviceToken,
            serverPublicKeyB64: serverPublicKeyB64,
            urlSession: urlSession
        )
    }

    deinit {
        if ownsURLSession {
            urlSession.invalidateAndCancel()
        }
    }

    public var connected: Bool {
        isAuthenticated && webSocketTask != nil
    }

    public func setEventHandler(_ handler: (@Sendable (JSONValue) -> Void)?) {
        self.eventHandler = handler
    }

    /// Establishes the WebSocket, performs Relay (if applicable) + E2EE v2 (`aes-256-gcm`) handshake
    /// and token authentication. Concurrent calls coalesce onto a single in-flight handshake task.
    public func connect(timeoutSeconds: TimeInterval = 10) async throws {
        if isAuthenticated, webSocketTask != nil {
            return
        }
        if let existing = connectingTask {
            try await existing.value
            return
        }

        connectGeneration &+= 1
        let gen = connectGeneration
        let task = Task {
            try await self.performConnect(timeoutSeconds: timeoutSeconds, generation: gen)
        }
        connectingTask = task
        defer {
            if connectGeneration == gen {
                connectingTask = nil
            }
        }
        try await task.value
    }

    /// Sends one authenticated JSON-RPC call over the E2EE v2 channel and awaits its result.
    /// When `retryOnReconnect` is true and a stale/zombie socket drops mid-flight, reconnects and retries once.
    public func call(
        method: String,
        params: [String: JSONValue]? = nil,
        timeoutSeconds: TimeInterval = 12,
        retryOnReconnect: Bool = true
    ) async throws -> JSONValue {
        do {
            return try await callOnce(method: method, params: params, timeoutSeconds: timeoutSeconds)
        } catch let err as OrcaRPCError {
            if retryOnReconnect, case .connectionClosed = err {
                await disconnect()
                try await connect()
                return try await callOnce(method: method, params: params, timeoutSeconds: timeoutSeconds)
            }
            throw err
        }
    }

    public func disconnect() async {
        connectGeneration &+= 1
        let inFlight = connectingTask
        connectingTask = nil
        inFlight?.cancel()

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

    /// Queries the Orca Relay Director for a moved cell assignment when a cell rejects with 4404/4408/4409/4503.
    public static func resolveRelayDirector(
        directorUrl: String,
        relayHostId: String,
        credential: String,
        currentEpoch: Int,
        timeoutSeconds: TimeInterval = 6
    ) async throws -> (cellUrl: String, assignmentEpoch: Int) {
        guard let url = RelayCredential.relayConnectWebSocketURL(baseUrl: directorUrl, relayHostId: relayHostId) else {
            throw OrcaRPCError.invalidEndpoint(directorUrl)
        }

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds + 2
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")

        let ws = session.webSocketTask(with: request)
        ws.resume()
        defer {
            ws.cancel(with: .goingAway, reason: nil)
        }

        let relayAuth = CanonicalJSON.encode(.object([
            "type": .string("relay-auth"),
            "v": .int(1),
            "mode": .string("connect"),
            "credential": .string(credential)
        ]))
        try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
            try await ws.send(.string(relayAuth))
        }

        let rawReply: URLSessionWebSocketTask.Message
        do {
            rawReply = try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                try await ws.receive()
            }
        } catch {
            if let closeErr = Self.relayRejectionFromCloseCode(ws) {
                throw closeErr
            }
            throw error
        }

        let text = try Self.extractPlaintextString(from: rawReply)
        guard let data = text.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw OrcaRPCError.invalidResponse
        }

        let msgType = json["type"]?.stringValue
        if msgType == "relay-hello", json["ok"]?.boolValue == false {
            let code = json["code"]?.intValue ?? 4400
            let reason = json["reason"]?.stringValue ?? json["message"]?.stringValue
            throw OrcaRPCError.relayRejected(code: code, message: reason)
        }

        guard msgType == "relay-moved",
              json["v"]?.intValue == 1,
              let newCellUrl = json["cellUrl"]?.stringValue,
              RelayCredential.canonicalHTTPSOrigin(newCellUrl) != nil,
              let newEpoch = json["assignmentEpoch"]?.intValue,
              newEpoch > currentEpoch else {
            throw OrcaRPCError.invalidResponse
        }

        return (cellUrl: newCellUrl, assignmentEpoch: newEpoch)
    }

    // MARK: - Internal

    private func performConnect(timeoutSeconds: TimeInterval, generation: UInt64) async throws {
        // Clean any leftover socket state from prior failed/dropped connection without bumping generation
        isAuthenticated = false
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        e2eeSession = nil

        let wsURL: URL
        let e2ee: OrcaE2EEv2Session
        var request: URLRequest
        let helloText: String

        switch target {
        case .direct(let endpoint):
            guard let url = URL(string: endpoint) else {
                throw OrcaRPCError.invalidEndpoint(endpoint)
            }
            wsURL = url
            e2ee = try OrcaE2EEv2Session(
                desktopPublicKeyB64: serverPublicKeyB64,
                transport: .direct
            )
            helloText = e2ee.helloText()
            request = URLRequest(url: wsURL)
            request.timeoutInterval = timeoutSeconds

        case .relay(let cellUrl, _, let relayHostId, let credential, _):
            guard let url = RelayCredential.relayConnectWebSocketURL(baseUrl: cellUrl, relayHostId: relayHostId) else {
                throw OrcaRPCError.invalidEndpoint(cellUrl)
            }
            wsURL = url
            e2ee = try OrcaE2EEv2Session(
                desktopPublicKeyB64: serverPublicKeyB64,
                transport: .relay,
                relayHostId: relayHostId
            )
            helloText = e2ee.helloText()
            request = URLRequest(url: wsURL)
            request.timeoutInterval = timeoutSeconds
            request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
            request.setValue(
                RelayCredential.base64URLEncode(Data(helloText.utf8)),
                forHTTPHeaderField: "x-orca-e2ee-hello"
            )
        }

        self.e2eeSession = e2ee
        let ws = urlSession.webSocketTask(with: request)
        ws.maximumMessageSize = 16 * 1024 * 1024
        self.webSocketTask = ws
        ws.resume()

        do {
            switch target {
            case .direct:
                // Step 1 (Direct): Send plaintext e2ee_hello (v2, aes-256-gcm)
                try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                    try await ws.send(.string(helloText))
                }

            case .relay(_, _, _, let credential, let expectedKind):
                // Step 1a (Relay): Send compatibility relay-auth frame
                let relayAuth = CanonicalJSON.encode(.object([
                    "type": .string("relay-auth"),
                    "v": .int(1),
                    "mode": .string("connect"),
                    "credential": .string(credential)
                ]))
                try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                    try await ws.send(.string(relayAuth))
                }

                // Step 1b (Relay): Receive plaintext relay-hello response
                let relayHelloMsg: URLSessionWebSocketTask.Message
                do {
                    relayHelloMsg = try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                        try await ws.receive()
                    }
                } catch {
                    if let closeErr = Self.relayRejectionFromCloseCode(ws) {
                        throw closeErr
                    }
                    throw error
                }
                let relayHelloText = try Self.extractPlaintextString(from: relayHelloMsg)
                guard let data = relayHelloText.data(using: .utf8),
                      let relayJSON = try? JSONDecoder().decode(JSONValue.self, from: data),
                      relayJSON["type"]?.stringValue == "relay-hello" else {
                    throw OrcaRPCError.relayRejected(code: 4400, message: "unexpected_relay_hello")
                }

                if relayJSON["ok"]?.boolValue != true {
                    let code = relayJSON["code"]?.intValue ?? 4400
                    let reason = relayJSON["reason"]?.stringValue
                        ?? relayJSON["message"]?.stringValue
                        ?? relayJSON["error"]?.stringValue
                    throw OrcaRPCError.relayRejected(code: code, message: reason)
                }

                guard relayJSON["credentialKind"]?.stringValue == expectedKind.rawValue else {
                    throw OrcaRPCError.relayRejected(code: 4401, message: "credential_kind_mismatch")
                }

                let forwarded = relayJSON["e2eeHelloForwarded"]?.boolValue ?? false
                if !forwarded {
                    try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                        try await ws.send(.string(helloText))
                    }
                }
            }

            // Step 2: Receive plaintext e2ee_ready
            let readyMsg: URLSessionWebSocketTask.Message
            do {
                readyMsg = try await withTimeout(seconds: timeoutSeconds, timeoutError: OrcaRPCError.handshakeTimeout) {
                    try await ws.receive()
                }
            } catch {
                if case .relay = target, let closeErr = Self.relayRejectionFromCloseCode(ws) {
                    throw closeErr
                }
                throw error
            }
            let readyText = try Self.extractPlaintextString(from: readyMsg)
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

            // Ensure we weren't superseded by disconnect() while awaiting handshake I/O
            guard self.connectGeneration == generation else {
                ws.cancel(with: .goingAway, reason: nil)
                throw OrcaRPCError.connectionClosed("superseded")
            }

            self.isAuthenticated = true
            self.receiveLoopTask = Task { [weak self] in
                await self?.runReceiveLoop(ws: ws, e2ee: e2ee, generation: generation)
            }
        } catch {
            ws.cancel(with: .goingAway, reason: nil)
            if self.connectGeneration == generation {
                self.isAuthenticated = false
                self.webSocketTask = nil
                self.e2eeSession = nil
            }
            throw error
        }
    }

    private func callOnce(
        method: String,
        params: [String: JSONValue]?,
        timeoutSeconds: TimeInterval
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
            "method": .string(method),
            "deviceToken": .string(deviceToken)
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

    private func runReceiveLoop(
        ws: URLSessionWebSocketTask,
        e2ee: OrcaE2EEv2Session,
        generation: UInt64
    ) async {
        while !Task.isCancelled {
            do {
                let message = try await ws.receive()
                let plaintext = try decryptMessage(message, with: e2ee)
                handleInboundPlaintext(plaintext)
            } catch {
                guard self.connectGeneration == generation else {
                    return
                }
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

    private static func extractPlaintextString(from message: URLSessionWebSocketTask.Message) throws -> String {
        switch message {
        case .string(let s):
            return s
        case .data(let d):
            guard let s = String(data: d, encoding: .utf8) else {
                throw OrcaE2EEError.unexpectedReady
            }
            return s
        @unknown default:
            throw OrcaE2EEError.unexpectedReady
        }
    }

    private static func relayRejectionFromCloseCode(_ ws: URLSessionWebSocketTask) -> OrcaRPCError? {
        let code = ws.closeCode.rawValue
        guard code >= 4000 && code <= 4999 else { return nil }
        let reason = ws.closeReason.flatMap { String(data: $0, encoding: .utf8) }
        return .relayRejected(code: code, message: reason)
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
