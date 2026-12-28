import Foundation

/// Active transport path used to reach the paired Orca desktop host.
public enum ActiveTransportKind: String, Codable, Equatable, Hashable, Sendable {
    case direct
    case relay

    public var displayLabel: String {
        switch self {
        case .direct: return "局域网直连"
        case .relay: return "Orca Relay (5G)"
        }
    }
}

/// Long-lived Orca Cloud Relay resume credential and cell routing state stored in iPhone Keychain.
public struct StoredRelayConfig: Codable, Equatable, Hashable, Sendable {
    public var directorUrl: String
    public var cellUrl: String
    public var assignmentEpoch: Int
    public var relayHostId: String
    public var resumeToken: String
    public var resumeTokenHash: String
    public var resumeVersion: Int
    public var resumeExpiresAtMs: Int64

    public init(
        directorUrl: String,
        cellUrl: String,
        assignmentEpoch: Int,
        relayHostId: String,
        resumeToken: String,
        resumeTokenHash: String,
        resumeVersion: Int,
        resumeExpiresAtMs: Int64
    ) {
        self.directorUrl = directorUrl
        self.cellUrl = cellUrl
        self.assignmentEpoch = assignmentEpoch
        self.relayHostId = relayHostId
        self.resumeToken = resumeToken
        self.resumeTokenHash = resumeTokenHash
        self.resumeVersion = resumeVersion
        self.resumeExpiresAtMs = resumeExpiresAtMs
    }

    public func isExpired(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        resumeExpiresAtMs > 0 && resumeExpiresAtMs <= nowMs
    }

    public func needsRotation(
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        thresholdMs: Int64 = 7 * 24 * 60 * 60 * 1000
    ) -> Bool {
        resumeExpiresAtMs > 0 && (resumeExpiresAtMs - nowMs) <= thresholdMs
    }
}

/// A paired Orca desktop host stored securely in iPhone Keychain (`AFTER_FIRST_UNLOCK`).
public struct PairedHostProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var endpoint: String
    public var deviceToken: String
    public var publicKeyB64: String
    public var pairedDeviceId: String?
    public var machineModel: String?
    public var appVersion: String?
    public var addedAt: Date
    public var lastConnectedAt: Date?
    public var directEndpoints: [String]
    public var relay: StoredRelayConfig?
    public var preferRelay: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        endpoint: String,
        deviceToken: String,
        publicKeyB64: String,
        pairedDeviceId: String? = nil,
        machineModel: String? = nil,
        appVersion: String? = nil,
        addedAt: Date = Date(),
        lastConnectedAt: Date? = nil,
        directEndpoints: [String] = [],
        relay: StoredRelayConfig? = nil,
        preferRelay: Bool = false
    ) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
        self.deviceToken = deviceToken
        self.publicKeyB64 = publicKeyB64
        self.pairedDeviceId = pairedDeviceId
        self.machineModel = machineModel
        self.appVersion = appVersion
        self.addedAt = addedAt
        self.lastConnectedAt = lastConnectedAt
        self.directEndpoints = directEndpoints
        self.relay = relay
        self.preferRelay = preferRelay
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case endpoint
        case deviceToken
        case publicKeyB64
        case pairedDeviceId
        case machineModel
        case appVersion
        case addedAt
        case lastConnectedAt
        case directEndpoints
        case relay
        case preferRelay
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.endpoint = try container.decode(String.self, forKey: .endpoint)
        self.deviceToken = try container.decode(String.self, forKey: .deviceToken)
        self.publicKeyB64 = try container.decode(String.self, forKey: .publicKeyB64)
        self.pairedDeviceId = try container.decodeIfPresent(String.self, forKey: .pairedDeviceId)
        self.machineModel = try container.decodeIfPresent(String.self, forKey: .machineModel)
        self.appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion)
        self.addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        self.lastConnectedAt = try container.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
        self.directEndpoints = try container.decodeIfPresent([String].self, forKey: .directEndpoints) ?? []
        self.relay = try container.decodeIfPresent(StoredRelayConfig.self, forKey: .relay)
        self.preferRelay = try container.decodeIfPresent(Bool.self, forKey: .preferRelay) ?? false
    }

    /// Public, token-free summary safe to sync to Apple Watch.
    public var watchDescriptor: WatchHostDescriptor {
        WatchHostDescriptor(
            id: id,
            name: name,
            endpointLabel: URL(string: endpoint)?.host ?? endpoint,
            machineModel: machineModel,
            appVersion: appVersion
        )
    }
}

/// Token-free host metadata sent to Apple Watch.
public struct WatchHostDescriptor: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let endpointLabel: String
    public let machineModel: String?
    public let appVersion: String?

    public init(
        id: String,
        name: String,
        endpointLabel: String,
        machineModel: String? = nil,
        appVersion: String? = nil
    ) {
        self.id = id
        self.name = name
        self.endpointLabel = endpointLabel
        self.machineModel = machineModel
        self.appVersion = appVersion
    }
}

/// Normalized lifecycle state for an Orca agent session.
public enum AgentRunState: String, Codable, Equatable, Hashable, Sendable {
    case needsInput = "needs_input"
    case working = "working"
    case failed = "failed"
    case done = "done"
    case stopped = "stopped"
    case idle = "idle"
    case unknown = "unknown"

    public static func from(rawState: String?, mainAgentState: String? = nil) -> AgentRunState {
        let candidate = (rawState ?? mainAgentState ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch candidate {
        case "needs_input", "needsinput", "waiting", "approval", "needs_attention", "attention", "prompt", "blocked":
            return .needsInput
        case "working", "running", "in_progress", "in-progress", "active", "streaming", "thinking", "starting":
            return .working
        case "failed", "error", "errored", "crashed":
            return .failed
        case "done", "finished", "completed", "complete":
            return .done
        case "stopped", "cancelled", "canceled", "interrupted":
            return .stopped
        case "idle", "ready", "sleeping", "asleep":
            return .idle
        default:
            return .unknown
        }
    }

    /// Higher priority floats to the top of the Watch agent list.
    public var sortRank: Int {
        switch self {
        case .needsInput: return 0
        case .failed: return 1
        case .working: return 2
        case .done: return 3
        case .stopped: return 4
        case .idle: return 5
        case .unknown: return 6
        }
    }

    public var displayTitle: String {
        switch self {
        case .needsInput: return "待处理"
        case .working: return "运行中"
        case .failed: return "异常"
        case .done: return "已完成"
        case .stopped: return "已停止"
        case .idle: return "空闲"
        case .unknown: return "未知"
        }
    }

    public var needsAttention: Bool {
        self == .needsInput || self == .failed
    }
}

/// Compact summary of one Agent session tailored for Apple Watch cards.
public struct AgentSummary: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String               // orcaSessionId
    public let hostId: String
    public let agentEngine: String      // claude, codex, antigravity, cursor, etc.
    public let kind: String             // chat or terminal
    public let state: AgentRunState
    public let title: String
    public let repo: String
    public let workspace: String
    public let lastSummary: String
    public let updatedAtMs: Int64
    public let pendingPromptCount: Int
    public let worktreeId: String?

    public init(
        id: String,
        hostId: String,
        agentEngine: String,
        kind: String,
        state: AgentRunState,
        title: String,
        repo: String,
        workspace: String,
        lastSummary: String,
        updatedAtMs: Int64,
        pendingPromptCount: Int = 0,
        worktreeId: String? = nil
    ) {
        self.id = id
        self.hostId = hostId
        self.agentEngine = agentEngine
        self.kind = kind
        self.state = state
        self.title = title
        self.repo = repo
        self.workspace = workspace
        self.lastSummary = lastSummary
        self.updatedAtMs = updatedAtMs
        self.pendingPromptCount = pendingPromptCount
        self.worktreeId = worktreeId
    }

    public var effectiveState: AgentRunState {
        pendingPromptCount > 0 ? .needsInput : state
    }

    public var updatedAtDate: Date {
        Date(timeIntervalSince1970: TimeInterval(updatedAtMs) / 1000.0)
    }

    public var engineDisplayName: String {
        switch agentEngine.lowercased() {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "antigravity": return "Antigravity"
        case "cursor": return "Cursor"
        case "copilot": return "Copilot"
        case "opencode", "opencode2": return "OpenCode"
        case "dsh", "deepseek": return "DeepSeek"
        default: return agentEngine.isEmpty ? "Agent" : agentEngine.capitalized
        }
    }

    /// Compact engine badge tailored for 42mm Apple Watch screens.
    public var compactEngineName: String {
        Self.compactEngineName(for: agentEngine, fallback: "Agent")
    }

    public static func compactEngineName(for rawEngine: String, fallback: String = "Agent") -> String {
        let lower = rawEngine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "antigravity": return "AGY"
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "cursor": return "Cursor"
        case "opencode", "opencode2": return "OC"
        case "deepseek", "dsh": return "DS"
        case "copilot": return "Copilot"
        case "": return fallback
        default: return WatchSnapshot.clip(rawEngine.capitalized, maxChars: 8)
        }
    }

    public var supportsChatSend: Bool {
        kind.lowercased() == "chat"
    }
}

/// One compact conversation or tool-progress entry for the Watch detail view.
public struct AgentMessageEntry: Codable, Equatable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case user
        case assistant
        case tool
        case status
    }

    public let id: String
    public let kind: Kind
    public let title: String?
    public let text: String
    public let state: String?

    public init(id: String, kind: Kind, title: String? = nil, text: String, state: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.state = state
    }
}

public struct PromptOption: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let description: String?
    public let intent: String?

    public init(id: String, label: String, description: String? = nil, intent: String? = nil) {
        self.id = id
        self.label = label
        self.description = description
        self.intent = intent
    }

    public var isDestructiveOrDeny: Bool {
        let lower = (intent ?? label).lowercased()
        return lower.contains("deny") || lower.contains("reject") || lower.contains("cancel") || lower.contains("decline") || lower.contains("拒绝")
    }

    public var isAllow: Bool {
        let lower = (intent ?? label).lowercased()
        return lower.contains("allow") || lower.contains("approve") || lower.contains("accept") || lower.contains("允许")
    }
}

/// A pending permission approval or AskUserQuestion bound strictly to `(hostId, sessionId, itemId, revision)`.
public struct PendingPrompt: Codable, Equatable, Identifiable, Hashable, Sendable {
    public enum PromptKind: String, Codable, Sendable {
        case approval
        case question
    }

    public var id: String { "\(sessionId)::\(itemId)" }
    public let hostId: String
    public let sessionId: String
    public let itemId: String
    public let revision: Int
    public let runtimeFence: Int?
    public let kind: PromptKind
    public let title: String
    public let detail: String?
    public let toolName: String?
    public let options: [PromptOption]

    public init(
        hostId: String,
        sessionId: String,
        itemId: String,
        revision: Int,
        runtimeFence: Int?,
        kind: PromptKind,
        title: String,
        detail: String?,
        toolName: String?,
        options: [PromptOption]
    ) {
        self.hostId = hostId
        self.sessionId = sessionId
        self.itemId = itemId
        self.revision = revision
        self.runtimeFence = runtimeFence
        self.kind = kind
        self.title = title
        self.detail = detail
        self.toolName = toolName
        self.options = options
    }
}

/// On-demand detail payload returned when opening one Agent on Apple Watch.
public struct AgentDetailPayload: Codable, Equatable, Sendable {
    public let hostId: String
    public let sessionId: String
    public let state: AgentRunState
    public let runtimeFence: Int?
    public let isWorking: Bool
    public let entries: [AgentMessageEntry]
    public let pendingPrompts: [PendingPrompt]
    public let fetchedAtMs: Int64

    public init(
        hostId: String,
        sessionId: String,
        state: AgentRunState,
        runtimeFence: Int?,
        isWorking: Bool,
        entries: [AgentMessageEntry],
        pendingPrompts: [PendingPrompt],
        fetchedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.hostId = hostId
        self.sessionId = sessionId
        self.state = state
        self.runtimeFence = runtimeFence
        self.isWorking = isWorking
        self.entries = entries
        self.pendingPrompts = pendingPrompts
        self.fetchedAtMs = fetchedAtMs
    }
}
