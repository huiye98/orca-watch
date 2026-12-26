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
