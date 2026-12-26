import Foundation

/// Compact summary of one Orca workspace / git worktree tailored for Apple Watch.
public struct WorkspaceSummary: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String               // worktreeId
    public let hostId: String
    public let repo: String
    public let displayName: String
    public let branch: String           // stripped of refs/heads/ prefix
    public let workspaceKind: String    // "git" | "folder-workspace"
    public let workspaceStatus: String  // "todo" | "in-progress" | "in-review" | "completed" | ""
    public let state: AgentRunState
    public let unread: Bool
    public let isPinned: Bool
    public let comment: String?
    public let agentCount: Int
    public let workingAgentCount: Int
    public let attentionAgentCount: Int
    public let agentIds: [String]       // associated orcaSessionId list
    public let topSummary: String
    public let lastActivityAtMs: Int64
    public let isBotHome: Bool

    public init(
        id: String,
        hostId: String,
        repo: String,
        displayName: String,
        branch: String = "",
        workspaceKind: String = "git",
        workspaceStatus: String = "",
        state: AgentRunState = .idle,
        unread: Bool = false,
        isPinned: Bool = false,
        comment: String? = nil,
        agentCount: Int = 0,
        workingAgentCount: Int = 0,
        attentionAgentCount: Int = 0,
        agentIds: [String] = [],
        topSummary: String = "",
        lastActivityAtMs: Int64 = 0,
        isBotHome: Bool = false
    ) {
        self.id = id
        self.hostId = hostId
        self.repo = repo
        self.displayName = displayName
        self.branch = Self.cleanBranchName(branch)
        self.workspaceKind = workspaceKind
        self.workspaceStatus = workspaceStatus
        self.state = state
        self.unread = unread
        self.isPinned = isPinned
        self.comment = comment
        self.agentCount = agentCount
        self.workingAgentCount = workingAgentCount
        self.attentionAgentCount = attentionAgentCount
        self.agentIds = agentIds
        self.topSummary = topSummary
        self.lastActivityAtMs = lastActivityAtMs
        self.isBotHome = isBotHome
    }

    public static func cleanBranchName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("refs/heads/") {
            return String(trimmed.dropFirst("refs/heads/".count))
        }
        return trimmed
    }

    public var lastActivityDate: Date {
        Date(timeIntervalSince1970: TimeInterval(lastActivityAtMs) / 1000.0)
    }

    public var isActiveWorkspace: Bool {
        isPinned || attentionAgentCount > 0 || workingAgentCount > 0 || state.needsAttention || state == .working
    }

    public var isFolderWorkspace: Bool {
        workspaceKind.lowercased() == "folder-workspace"
    }

    public var workspaceStatusLabel: String? {
        switch workspaceStatus.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "in-progress", "in_progress": return "进行中"
        case "in-review", "in_review": return "待审"
        case "todo": return "待办"
        case "completed", "done": return "已完成"
        default: return nil
        }
    }

    public var agentBadgeText: String? {
        guard agentCount > 0 else { return nil }
        if workingAgentCount > 0 {
            return "\(agentCount)·\(workingAgentCount)▶"
        }
        return "\(agentCount)"
    }
}
