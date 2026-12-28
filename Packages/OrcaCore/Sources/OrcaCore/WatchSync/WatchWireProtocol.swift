import Foundation

/// Commands initiated by Apple Watch and handled by the iPhone Companion over `WatchConnectivity`.
public enum WatchCommand: Codable, Equatable, Sendable {
    case refreshSnapshot(forceUsageRefresh: Bool)
    case selectHost(hostId: String)
    case fetchAgentDetail(hostId: String, sessionId: String, limit: Int)
    case fetchBotDetail(hostId: String, botId: String)
    case sendMessage(
        hostId: String,
        sessionId: String,
        text: String,
        steerNow: Bool,
        runtimeFence: Int? = nil,
        idempotencyKey: String
    )
    case respondToPrompt(
        hostId: String,
        sessionId: String,
        itemId: String,
        expectedRevision: Int,
        runtimeFence: Int?,
        promptKind: PendingPrompt.PromptKind,
        optionId: String,
        feedback: String?,
        idempotencyKey: String
    )
    case cancelAgent(
        hostId: String,
        sessionId: String,
        runtimeFence: Int?,
        idempotencyKey: String
    )

    private enum CodingKeys: String, CodingKey {
        case refreshSnapshot
        case selectHost
        case fetchAgentDetail
        case fetchBotDetail
        case sendMessage
        case respondToPrompt
        case cancelAgent
    }

    private enum RefreshSnapshotKeys: String, CodingKey { case forceUsageRefresh }
    private enum SelectHostKeys: String, CodingKey { case hostId }
    private enum FetchAgentDetailKeys: String, CodingKey { case hostId, sessionId, limit }
    private enum FetchBotDetailKeys: String, CodingKey { case hostId, botId }
    private enum SendMessageKeys: String, CodingKey {
        case hostId, sessionId, text, steerNow, runtimeFence, idempotencyKey
    }
    private enum RespondToPromptKeys: String, CodingKey {
        case hostId, sessionId, itemId, expectedRevision, runtimeFence, promptKind, optionId, feedback, idempotencyKey
    }
    private enum CancelAgentKeys: String, CodingKey {
        case hostId, sessionId, runtimeFence, idempotencyKey
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: container.codingPath, debugDescription: "Empty WatchCommand payload")
            )
        }
        switch key {
        case .refreshSnapshot:
            let nested = try container.nestedContainer(keyedBy: RefreshSnapshotKeys.self, forKey: .refreshSnapshot)
            self = .refreshSnapshot(
                forceUsageRefresh: try nested.decode(Bool.self, forKey: .forceUsageRefresh)
            )
        case .selectHost:
            let nested = try container.nestedContainer(keyedBy: SelectHostKeys.self, forKey: .selectHost)
            self = .selectHost(hostId: try nested.decode(String.self, forKey: .hostId))
        case .fetchAgentDetail:
            let nested = try container.nestedContainer(keyedBy: FetchAgentDetailKeys.self, forKey: .fetchAgentDetail)
            self = .fetchAgentDetail(
                hostId: try nested.decode(String.self, forKey: .hostId),
                sessionId: try nested.decode(String.self, forKey: .sessionId),
                limit: try nested.decode(Int.self, forKey: .limit)
            )
        case .fetchBotDetail:
            let nested = try container.nestedContainer(keyedBy: FetchBotDetailKeys.self, forKey: .fetchBotDetail)
            self = .fetchBotDetail(
                hostId: try nested.decode(String.self, forKey: .hostId),
                botId: try nested.decode(String.self, forKey: .botId)
            )
        case .sendMessage:
            let nested = try container.nestedContainer(keyedBy: SendMessageKeys.self, forKey: .sendMessage)
            self = .sendMessage(
                hostId: try nested.decode(String.self, forKey: .hostId),
                sessionId: try nested.decode(String.self, forKey: .sessionId),
                text: try nested.decode(String.self, forKey: .text),
                steerNow: try nested.decode(Bool.self, forKey: .steerNow),
                runtimeFence: try nested.decodeIfPresent(Int.self, forKey: .runtimeFence),
                idempotencyKey: try nested.decode(String.self, forKey: .idempotencyKey)
            )
        case .respondToPrompt:
            let nested = try container.nestedContainer(keyedBy: RespondToPromptKeys.self, forKey: .respondToPrompt)
            self = .respondToPrompt(
                hostId: try nested.decode(String.self, forKey: .hostId),
                sessionId: try nested.decode(String.self, forKey: .sessionId),
                itemId: try nested.decode(String.self, forKey: .itemId),
                expectedRevision: try nested.decode(Int.self, forKey: .expectedRevision),
                runtimeFence: try nested.decodeIfPresent(Int.self, forKey: .runtimeFence),
                promptKind: try nested.decode(PendingPrompt.PromptKind.self, forKey: .promptKind),
                optionId: try nested.decode(String.self, forKey: .optionId),
                feedback: try nested.decodeIfPresent(String.self, forKey: .feedback),
                idempotencyKey: try nested.decode(String.self, forKey: .idempotencyKey)
            )
        case .cancelAgent:
            let nested = try container.nestedContainer(keyedBy: CancelAgentKeys.self, forKey: .cancelAgent)
            self = .cancelAgent(
                hostId: try nested.decode(String.self, forKey: .hostId),
                sessionId: try nested.decode(String.self, forKey: .sessionId),
                runtimeFence: try nested.decodeIfPresent(Int.self, forKey: .runtimeFence),
                idempotencyKey: try nested.decode(String.self, forKey: .idempotencyKey)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .refreshSnapshot(let forceUsageRefresh):
            var nested = container.nestedContainer(keyedBy: RefreshSnapshotKeys.self, forKey: .refreshSnapshot)
            try nested.encode(forceUsageRefresh, forKey: .forceUsageRefresh)
        case .selectHost(let hostId):
            var nested = container.nestedContainer(keyedBy: SelectHostKeys.self, forKey: .selectHost)
            try nested.encode(hostId, forKey: .hostId)
        case .fetchAgentDetail(let hostId, let sessionId, let limit):
            var nested = container.nestedContainer(keyedBy: FetchAgentDetailKeys.self, forKey: .fetchAgentDetail)
            try nested.encode(hostId, forKey: .hostId)
            try nested.encode(sessionId, forKey: .sessionId)
            try nested.encode(limit, forKey: .limit)
        case .fetchBotDetail(let hostId, let botId):
            var nested = container.nestedContainer(keyedBy: FetchBotDetailKeys.self, forKey: .fetchBotDetail)
            try nested.encode(hostId, forKey: .hostId)
            try nested.encode(botId, forKey: .botId)
        case .sendMessage(let hostId, let sessionId, let text, let steerNow, let runtimeFence, let idempotencyKey):
            var nested = container.nestedContainer(keyedBy: SendMessageKeys.self, forKey: .sendMessage)
            try nested.encode(hostId, forKey: .hostId)
            try nested.encode(sessionId, forKey: .sessionId)
            try nested.encode(text, forKey: .text)
            try nested.encode(steerNow, forKey: .steerNow)
            try nested.encodeIfPresent(runtimeFence, forKey: .runtimeFence)
            try nested.encode(idempotencyKey, forKey: .idempotencyKey)
        case .respondToPrompt(
            let hostId, let sessionId, let itemId, let expectedRevision,
            let runtimeFence, let promptKind, let optionId, let feedback, let idempotencyKey
        ):
            var nested = container.nestedContainer(keyedBy: RespondToPromptKeys.self, forKey: .respondToPrompt)
            try nested.encode(hostId, forKey: .hostId)
            try nested.encode(sessionId, forKey: .sessionId)
            try nested.encode(itemId, forKey: .itemId)
            try nested.encode(expectedRevision, forKey: .expectedRevision)
            try nested.encodeIfPresent(runtimeFence, forKey: .runtimeFence)
            try nested.encode(promptKind, forKey: .promptKind)
            try nested.encode(optionId, forKey: .optionId)
            try nested.encodeIfPresent(feedback, forKey: .feedback)
            try nested.encode(idempotencyKey, forKey: .idempotencyKey)
        case .cancelAgent(let hostId, let sessionId, let runtimeFence, let idempotencyKey):
            var nested = container.nestedContainer(keyedBy: CancelAgentKeys.self, forKey: .cancelAgent)
            try nested.encode(hostId, forKey: .hostId)
            try nested.encode(sessionId, forKey: .sessionId)
            try nested.encodeIfPresent(runtimeFence, forKey: .runtimeFence)
            try nested.encode(idempotencyKey, forKey: .idempotencyKey)
        }
    }
}

/// Typed reply sent back from iPhone Companion to Apple Watch.
public enum WatchCommandReply: Codable, Equatable, Sendable {
    case snapshot(WatchSnapshot)
    case agentDetail(AgentDetailPayload)
    case botDetail(BotDetailPayload)
    case actionAck(ok: Bool, message: String)
    case failure(message: String)
}

/// Keys and helpers for serializing commands/snapshots into `WCSession` `[String: Any]` dictionaries.
public enum WatchWireCodec {
    public static let commandKey = "orca.cmd.v1"
    public static let replyKey = "orca.reply.v1"
    public static let snapshotContextKey = "orca.snapshot.v1"

    public static func encodeCommand(_ command: WatchCommand) throws -> [String: Any] {
        let data = try JSONEncoder().encode(command)
        return [commandKey: data]
    }

    public static func decodeCommand(from message: [String: Any]) throws -> WatchCommand {
        guard let data = message[commandKey] as? Data else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: [], debugDescription: "Missing \(commandKey) payload")
            )
        }
        return try JSONDecoder().decode(WatchCommand.self, from: data)
    }

    public static func encodeReply(_ reply: WatchCommandReply) throws -> [String: Any] {
        let data = try JSONEncoder().encode(reply)
        return [replyKey: data]
    }

    public static func decodeReply(from payload: [String: Any]) throws -> WatchCommandReply {
        guard let data = payload[replyKey] as? Data else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: [], debugDescription: "Missing \(replyKey) payload")
            )
        }
        return try JSONDecoder().decode(WatchCommandReply.self, from: data)
    }

    public static func encodeSnapshotContext(_ snapshot: WatchSnapshot) throws -> [String: Any] {
        let data = try JSONEncoder().encode(snapshot)
        return [snapshotContextKey: data]
    }

    public static func decodeSnapshotContext(from context: [String: Any]) -> WatchSnapshot? {
        guard let data = context[snapshotContextKey] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchSnapshot.self, from: data)
    }
}
