import Foundation

/// Compact summary of an Orca Bot merged from `bots.list` and `bots.roster`.
public struct BotSummary: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public let hostId: String
    public let name: String
    public let agent: String
    public let model: String?
    public let avatarColor: String?
    public let paused: Bool
    public let state: AgentRunState
    public let needsYouCount: Int
    public let chatCount: Int
    public let chatSessionId: String?
    public let specialty: String
    public let updatedAtMs: Int64

    public init(
        id: String,
        hostId: String,
        name: String,
        agent: String,
        model: String? = nil,
        avatarColor: String? = nil,
        paused: Bool = false,
        state: AgentRunState = .idle,
        needsYouCount: Int = 0,
        chatCount: Int = 0,
        chatSessionId: String? = nil,
        specialty: String = "",
        updatedAtMs: Int64 = 0
    ) {
        self.id = id
        self.hostId = hostId
        self.name = name
        self.agent = agent
        self.model = model
        self.avatarColor = avatarColor
        self.paused = paused
        self.state = state
        self.needsYouCount = needsYouCount
        self.chatCount = chatCount
        self.chatSessionId = chatSessionId
        self.specialty = specialty
        self.updatedAtMs = updatedAtMs
    }

    public var updatedAtDate: Date {
        Date(timeIntervalSince1970: TimeInterval(updatedAtMs) / 1000.0)
    }

    public var engineDisplayName: String {
        switch agent.lowercased() {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "antigravity": return "Antigravity"
        case "cursor": return "Cursor"
        case "copilot": return "Copilot"
        case "opencode", "opencode2": return "OpenCode"
        case "dsh", "deepseek": return "DeepSeek"
        default: return agent.isEmpty ? "Bot" : agent.capitalized
        }
    }

    /// Compact engine badge tailored for 42mm Apple Watch screens.
    public var compactEngineName: String {
        AgentSummary.compactEngineName(for: agent, fallback: "Bot")
    }

    /// Shortened model label tailored for small Apple Watch displays.
    public var shortModelName: String? {
        guard let raw = model?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        var cleaned = raw
        if let bracketIdx = cleaned.firstIndex(of: "[") {
            cleaned = String(cleaned[..<bracketIdx])
        }
        for prefix in ["anthropic/", "openai/", "google/"] {
            if cleaned.lowercased().hasPrefix(prefix), cleaned.count > prefix.count + 2 {
                cleaned = String(cleaned.dropFirst(prefix.count))
                break
            }
        }
        let lower = cleaned.lowercased()
        for family in ["gemini-", "gpt-", "sonnet-", "opus-", "haiku-", "deepseek-"] {
            if let range = lower.range(of: family), range.lowerBound > lower.startIndex {
                let offset = lower.distance(from: lower.startIndex, to: range.lowerBound)
                cleaned = String(cleaned.dropFirst(offset))
                break
            }
        }
        if cleaned.lowercased().hasPrefix("claude-"), cleaned.count > "claude-".count + 2 {
            cleaned = String(cleaned.dropFirst("claude-".count))
        }
        return WatchSnapshot.clip(cleaned, maxChars: 22)
    }

    /// Ultra-compact model token for 42mm Bots list meta row (e.g. `gemini-helium` -> `helium`).
    public var compactModelName: String? {
        guard var shortened = shortModelName else { return nil }
        if shortened.lowercased().hasPrefix("gemini-"), shortened.count > "gemini-".count + 2 {
            shortened = String(shortened.dropFirst("gemini-".count))
        }
        return WatchSnapshot.clip(shortened, maxChars: 14)
    }

    public var initialCharacter: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "B" }
        return String(first).uppercased()
    }

    /// Builds an `AgentSummary` targeting this bot's Home Chat for direct navigation into `AgentDetailView`.
    public func makeHomeAgentSummary() -> AgentSummary? {
        guard let sessionId = chatSessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sessionId.isEmpty else {
            return nil
        }
        return AgentSummary(
            id: sessionId,
            hostId: hostId,
            agentEngine: agent,
            kind: "chat",
            state: state,
            title: "\(name) · Home",
            repo: name,
            workspace: "Home",
            lastSummary: specialty,
            updatedAtMs: updatedAtMs,
            pendingPromptCount: needsYouCount
        )
    }
}

/// Summary of one conversation owned by a Bot (from `bots.chats`).
public struct BotChatSummary: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let lastActivityAtMs: Int64
    public let lastAsked: String?
    public let lastSaid: String?
    public let isHome: Bool
    public let isClosed: Bool

    public init(
        id: String,
        title: String,
        lastActivityAtMs: Int64 = 0,
        lastAsked: String? = nil,
        lastSaid: String? = nil,
        isHome: Bool = false,
        isClosed: Bool = false
    ) {
        self.id = id
        self.title = title
        self.lastActivityAtMs = lastActivityAtMs
        self.lastAsked = lastAsked
        self.lastSaid = lastSaid
        self.isHome = isHome
        self.isClosed = isClosed
    }

    public var lastActivityDate: Date {
        Date(timeIntervalSince1970: TimeInterval(lastActivityAtMs) / 1000.0)
    }

    public var previewText: String? {
        if let said = lastSaid, !said.isEmpty { return said }
        if let asked = lastAsked, !asked.isEmpty { return asked }
        return nil
    }

    public func makeAgentSummary(for bot: BotSummary) -> AgentSummary {
        AgentSummary(
            id: id,
            hostId: bot.hostId,
            agentEngine: bot.agent,
            kind: "chat",
            state: isClosed ? .done : bot.state,
            title: title.isEmpty ? (isHome ? "\(bot.name) · Home" : bot.name) : title,
            repo: bot.name,
            workspace: isHome ? "Home" : title,
            lastSummary: previewText ?? "",
            updatedAtMs: lastActivityAtMs > 0 ? lastActivityAtMs : bot.updatedAtMs
        )
    }
}

/// One activity record for a Bot (from `bots.activity`).
public struct BotActivityItem: Codable, Equatable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case inProgress
        case completed
        case automation
    }

    public let id: String
    public let title: String
    public let kind: Kind
    public let status: String
    public let summary: String?
    public let sessionId: String?
    public let atMs: Int64

    public init(
        id: String,
        title: String,
        kind: Kind,
        status: String,
        summary: String? = nil,
        sessionId: String? = nil,
        atMs: Int64 = 0
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
        self.summary = summary
        self.sessionId = sessionId
        self.atMs = atMs
    }

    public var atDate: Date {
        Date(timeIntervalSince1970: TimeInterval(atMs) / 1000.0)
    }

    public var statusDisplayLabel: String {
        switch status.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "working", "running", "in_progress", "in-progress", "active":
            return "进行中"
        case "completed", "done", "succeeded", "ok", "success":
            return "已完成"
        case "failed", "error", "failing":
            return "异常"
        case "interrupted", "stopped", "cancelled", "canceled":
            return "已中断"
        case "enabled", "scheduled":
            return "定时中"
        case "disabled", "paused":
            return "已关闭"
        default:
            return status.isEmpty ? (kind == .automation ? "定时" : "记录") : status
        }
    }
}

/// On-demand detail payload returned when opening a Bot on Apple Watch.
public struct BotDetailPayload: Codable, Equatable, Sendable {
    public let hostId: String
    public let botId: String
    public let chats: [BotChatSummary]
    public let activities: [BotActivityItem]
    public let fetchedAtMs: Int64

    public init(
        hostId: String,
        botId: String,
        chats: [BotChatSummary],
        activities: [BotActivityItem],
        fetchedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.hostId = hostId
        self.botId = botId
        self.chats = chats
        self.activities = activities
        self.fetchedAtMs = fetchedAtMs
    }
}
