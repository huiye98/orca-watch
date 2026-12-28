import Foundation

public enum HostConnectionStatus: String, Codable, Equatable, Sendable {
    case unpaired
    case connecting
    case connected
    case disconnected
    case authError

    public var displayLabel: String {
        switch self {
        case .unpaired: return "未配对"
        case .connecting: return "连接中"
        case .connected: return "已连接"
        case .disconnected: return "未连接"
        case .authError: return "认证失败"
        }
    }
}

/// Bounded snapshot pushed over `WatchConnectivity` (`updateApplicationContext` / `sendMessage`).
/// Guaranteed to stay strictly below the 60 KB WatchConnectivity budget.
public struct WatchSnapshot: Codable, Equatable, Sendable {
    public static let maxEncodedBytes = 56 * 1024
    public static let schemaVersion = 1

    public let version: Int
    public let generatedAtMs: Int64
    public let connectionStatus: HostConnectionStatus
    public let statusMessage: String?
    public let activeHostId: String?
    public let hosts: [WatchHostDescriptor]
    public let agents: [AgentSummary]
    public let worktrees: [WorkspaceSummary]
    public let bots: [BotSummary]
    public let usage: UsageSnapshot
    public let truncatedAgentCount: Int
    public let truncatedWorktreeCount: Int
    public let transportKind: ActiveTransportKind?

    public init(
        version: Int = WatchSnapshot.schemaVersion,
        generatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        connectionStatus: HostConnectionStatus,
        statusMessage: String? = nil,
        activeHostId: String? = nil,
        hosts: [WatchHostDescriptor] = [],
        agents: [AgentSummary] = [],
        worktrees: [WorkspaceSummary] = [],
        bots: [BotSummary] = [],
        usage: UsageSnapshot = UsageSnapshot(),
        truncatedAgentCount: Int = 0,
        truncatedWorktreeCount: Int = 0,
        transportKind: ActiveTransportKind? = nil
    ) {
        self.version = version
        self.generatedAtMs = generatedAtMs
        self.connectionStatus = connectionStatus
        self.statusMessage = statusMessage
        self.activeHostId = activeHostId
        self.hosts = hosts
        self.agents = agents
        self.worktrees = worktrees
        self.bots = bots
        self.usage = usage
        self.truncatedAgentCount = truncatedAgentCount
        self.truncatedWorktreeCount = truncatedWorktreeCount
        self.transportKind = transportKind
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case generatedAtMs
        case connectionStatus
        case statusMessage
        case activeHostId
        case hosts
        case agents
        case worktrees
        case bots
        case usage
        case truncatedAgentCount
        case truncatedWorktreeCount
        case transportKind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.schemaVersion
        self.generatedAtMs = try container.decodeIfPresent(Int64.self, forKey: .generatedAtMs)
            ?? Int64(Date().timeIntervalSince1970 * 1000)
        self.connectionStatus = try container.decodeIfPresent(HostConnectionStatus.self, forKey: .connectionStatus)
            ?? .disconnected
        self.statusMessage = try container.decodeIfPresent(String.self, forKey: .statusMessage)
        self.activeHostId = try container.decodeIfPresent(String.self, forKey: .activeHostId)
        self.hosts = try container.decodeIfPresent([WatchHostDescriptor].self, forKey: .hosts) ?? []
        self.agents = try container.decodeIfPresent([AgentSummary].self, forKey: .agents) ?? []
        self.worktrees = try container.decodeIfPresent([WorkspaceSummary].self, forKey: .worktrees) ?? []
        self.bots = try container.decodeIfPresent([BotSummary].self, forKey: .bots) ?? []
        self.usage = try container.decodeIfPresent(UsageSnapshot.self, forKey: .usage) ?? UsageSnapshot()
        self.truncatedAgentCount = try container.decodeIfPresent(Int.self, forKey: .truncatedAgentCount) ?? 0
        self.truncatedWorktreeCount = try container.decodeIfPresent(Int.self, forKey: .truncatedWorktreeCount) ?? 0
        self.transportKind = try container.decodeIfPresent(ActiveTransportKind.self, forKey: .transportKind)
    }

    public static let empty = WatchSnapshot(
        connectionStatus: .unpaired,
        statusMessage: "请在 iPhone 伴侣 App 中扫描 Mac Orca 二维码配对"
    )

    public var activeHost: WatchHostDescriptor? {
        hosts.first { $0.id == activeHostId } ?? hosts.first
    }

    public var needsAttentionCount: Int {
        agents.filter { $0.effectiveState.needsAttention }.count
    }

    public var workingCount: Int {
        agents.filter { $0.effectiveState == .working }.count
    }

    public var botNeedsYouCount: Int {
        bots.reduce(0) { $0 + max(0, $1.needsYouCount) }
    }

    public var generatedAtDate: Date {
        Date(timeIntervalSince1970: TimeInterval(generatedAtMs) / 1000.0)
    }

    /// Dynamically resolves all Agent sessions belonging to a given workspace from the latest snapshot.
    public func agents(for workspace: WorkspaceSummary) -> [AgentSummary] {
        let idSet = Set(workspace.agentIds)
        var seen = Set<String>()
        var result: [AgentSummary] = []
        for agent in agents {
            let matchesId = idSet.contains(agent.id)
            let matchesWorktree = (agent.worktreeId != nil && agent.worktreeId == workspace.id)
            if (matchesId || matchesWorktree) && !seen.contains(agent.id) {
                seen.insert(agent.id)
                result.append(agent)
            }
        }
        return result
    }

    /// Sorts agents, worktrees, and bots by priority and trims progressively
    /// so the serialized JSON never exceeds `maxBytes`.
    public static func bounded(
        connectionStatus: HostConnectionStatus,
        statusMessage: String? = nil,
        activeHostId: String?,
        hosts: [WatchHostDescriptor],
        agents: [AgentSummary],
        worktrees: [WorkspaceSummary] = [],
        bots: [BotSummary] = [],
        usage: UsageSnapshot,
        transportKind: ActiveTransportKind? = nil,
        maxBytes: Int = WatchSnapshot.maxEncodedBytes
    ) -> WatchSnapshot {
        let sortedAgents = agents.sorted { lhs, rhs in
            if lhs.effectiveState.sortRank != rhs.effectiveState.sortRank {
                return lhs.effectiveState.sortRank < rhs.effectiveState.sortRank
            }
            return lhs.updatedAtMs > rhs.updatedAtMs
        }

        let sortedWorktrees = worktrees.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            let lhsAtt = lhs.attentionAgentCount > 0
            let rhsAtt = rhs.attentionAgentCount > 0
            if lhsAtt != rhsAtt { return lhsAtt }
            let lhsWork = lhs.workingAgentCount > 0
            let rhsWork = rhs.workingAgentCount > 0
            if lhsWork != rhsWork { return lhsWork }
            if lhs.unread != rhs.unread { return lhs.unread }
            return lhs.lastActivityAtMs > rhs.lastActivityAtMs
        }

        let sortedBots = bots.sorted { lhs, rhs in
            let lhsNeeds = lhs.needsYouCount > 0
            let rhsNeeds = rhs.needsYouCount > 0
            if lhsNeeds != rhsNeeds { return lhsNeeds }
            if lhs.paused != rhs.paused { return !lhs.paused }
            return lhs.updatedAtMs > rhs.updatedAtMs
        }

        func compactAgents(_ list: [AgentSummary], summaryMax: Int) -> [AgentSummary] {
            list.map { agent in
                AgentSummary(
                    id: agent.id,
                    hostId: agent.hostId,
                    agentEngine: agent.agentEngine,
                    kind: agent.kind,
                    state: agent.state,
                    title: Self.clip(agent.title, maxChars: 72),
                    repo: Self.clip(agent.repo, maxChars: 36),
                    workspace: Self.clip(agent.workspace, maxChars: 42),
                    lastSummary: summaryMax > 0 ? Self.clip(agent.lastSummary, maxChars: summaryMax) : "",
                    updatedAtMs: agent.updatedAtMs,
                    pendingPromptCount: agent.pendingPromptCount,
                    worktreeId: agent.worktreeId
                )
            }
        }

        func compactWorktrees(_ list: [WorkspaceSummary], summaryMax: Int, commentMax: Int) -> [WorkspaceSummary] {
            list.map { wt in
                WorkspaceSummary(
                    id: wt.id,
                    hostId: wt.hostId,
                    repo: Self.clip(wt.repo, maxChars: 36),
                    displayName: Self.clip(wt.displayName, maxChars: 42),
                    branch: Self.clip(wt.branch, maxChars: 42),
                    workspaceKind: wt.workspaceKind,
                    workspaceStatus: wt.workspaceStatus,
                    state: wt.state,
                    unread: wt.unread,
                    isPinned: wt.isPinned,
                    comment: commentMax > 0 ? wt.comment.flatMap {
                        let c = Self.clip($0, maxChars: commentMax)
                        return c.isEmpty ? nil : c
                    } : nil,
                    agentCount: wt.agentCount,
                    workingAgentCount: wt.workingAgentCount,
                    attentionAgentCount: wt.attentionAgentCount,
                    agentIds: Array(wt.agentIds.prefix(8)),
                    topSummary: summaryMax > 0 ? Self.clip(wt.topSummary, maxChars: summaryMax) : "",
                    lastActivityAtMs: wt.lastActivityAtMs,
                    isBotHome: wt.isBotHome
                )
            }
        }

        func compactBots(_ list: [BotSummary], specialtyMax: Int) -> [BotSummary] {
            list.map { bot in
                BotSummary(
                    id: bot.id,
                    hostId: bot.hostId,
                    name: Self.clip(bot.name, maxChars: 36),
                    agent: bot.agent,
                    model: bot.model.map { Self.clip($0, maxChars: 42) },
                    avatarColor: bot.avatarColor,
                    paused: bot.paused,
                    state: bot.state,
                    needsYouCount: bot.needsYouCount,
                    chatCount: bot.chatCount,
                    chatSessionId: bot.chatSessionId,
                    specialty: specialtyMax > 0 ? Self.clip(bot.specialty, maxChars: specialtyMax) : "",
                    updatedAtMs: bot.updatedAtMs
                )
            }
        }

        let encoder = JSONEncoder()
        let clippedStatus = statusMessage.map { Self.clip($0, maxChars: 120) }

        func fits(_ candidate: WatchSnapshot) -> Bool {
            guard let data = try? encoder.encode(candidate) else { return false }
            return data.count <= maxBytes
        }

        // Pass 1: Standard text budgets, progressively trim agents/worktrees/bots
        let baseAgents = compactAgents(sortedAgents, summaryMax: 120)
        let baseWorktrees = compactWorktrees(sortedWorktrees, summaryMax: 96, commentMax: 64)
        let baseBots = compactBots(sortedBots, specialtyMax: 110)

        var agentLimit = min(baseAgents.count, 40)
        var worktreeLimit = min(baseWorktrees.count, 40)
        var botLimit = min(baseBots.count, 24)

        let fullCandidate = WatchSnapshot(
            connectionStatus: connectionStatus,
            statusMessage: clippedStatus,
            activeHostId: activeHostId,
            hosts: hosts,
            agents: Array(baseAgents.prefix(agentLimit)),
            worktrees: Array(baseWorktrees.prefix(worktreeLimit)),
            bots: Array(baseBots.prefix(botLimit)),
            usage: usage,
            truncatedAgentCount: max(0, sortedAgents.count - agentLimit),
            truncatedWorktreeCount: max(0, sortedWorktrees.count - worktreeLimit),
            transportKind: transportKind
        )
        if fits(fullCandidate) {
            return fullCandidate
        }

        // Pass 2: Tighten text summaries first so we preserve more items
        let tightAgents = compactAgents(sortedAgents, summaryMax: 64)
        let tightWorktrees = compactWorktrees(sortedWorktrees, summaryMax: 48, commentMax: 0)
        let tightBots = compactBots(sortedBots, specialtyMax: 56)

        var currentUsage = usage
        var step = 0
        while step < 24 {
            step += 1
            let candidate = WatchSnapshot(
                connectionStatus: connectionStatus,
                statusMessage: clippedStatus,
                activeHostId: activeHostId,
                hosts: hosts,
                agents: Array(tightAgents.prefix(agentLimit)),
                worktrees: Array(tightWorktrees.prefix(worktreeLimit)),
                bots: Array(tightBots.prefix(botLimit)),
                usage: currentUsage,
                truncatedAgentCount: max(0, sortedAgents.count - agentLimit),
                truncatedWorktreeCount: max(0, sortedWorktrees.count - worktreeLimit),
                transportKind: transportKind
            )
            if fits(candidate) {
                return candidate
            }

            // Trim lower-priority tail of worktrees & agents first, then bots, then daily chart points
            if worktreeLimit > 12 || agentLimit > 12 {
                if worktreeLimit >= agentLimit && worktreeLimit > 0 {
                    worktreeLimit = max(0, worktreeLimit - max(2, worktreeLimit / 4))
                } else if agentLimit > 0 {
                    agentLimit = max(0, agentLimit - max(2, agentLimit / 4))
                }
            } else if !currentUsage.dailyPoints.isEmpty {
                currentUsage = UsageSnapshot(
                    providers: currentUsage.providers,
                    stats: currentUsage.stats,
                    dailyPoints: [],
                    updatedAtMs: currentUsage.updatedAtMs
                )
            } else if worktreeLimit > 0 || agentLimit > 0 {
                worktreeLimit = max(0, worktreeLimit - max(1, worktreeLimit / 2))
                agentLimit = max(0, agentLimit - max(1, agentLimit / 2))
            } else if botLimit > 0 {
                botLimit = max(0, botLimit - max(1, botLimit / 2))
            } else {
                break
            }
        }

        // Pass 3: Strip summaries entirely if tight budget (e.g., very small maxBytes in tests)
        let bareAgents = compactAgents(sortedAgents, summaryMax: 0)
        let bareWorktrees = compactWorktrees(sortedWorktrees, summaryMax: 0, commentMax: 0)
        let bareBots = compactBots(sortedBots, specialtyMax: 0)
        var bAgents = min(bareAgents.count, 8)
        var bWorktrees = min(bareWorktrees.count, 8)
        var bBots = min(bareBots.count, 8)
        while bAgents > 0 || bWorktrees > 0 || bBots > 0 {
            let candidate = WatchSnapshot(
                connectionStatus: connectionStatus,
                statusMessage: statusMessage.map { Self.clip($0, maxChars: 80) },
                activeHostId: activeHostId,
                hosts: Array(hosts.prefix(5)),
                agents: Array(bareAgents.prefix(bAgents)),
                worktrees: Array(bareWorktrees.prefix(bWorktrees)),
                bots: Array(bareBots.prefix(bBots)),
                usage: UsageSnapshot(
                    providers: Array(usage.providers.prefix(6)),
                    stats: usage.stats,
                    dailyPoints: [],
                    updatedAtMs: usage.updatedAtMs
                ),
                truncatedAgentCount: max(0, sortedAgents.count - bAgents),
                truncatedWorktreeCount: max(0, sortedWorktrees.count - bWorktrees),
                transportKind: transportKind
            )
            if fits(candidate) {
                return candidate
            }
            if bWorktrees > 0 { bWorktrees = max(0, bWorktrees - max(1, bWorktrees / 2)) }
            else if bAgents > 0 { bAgents = max(0, bAgents - max(1, bAgents / 2)) }
            else { bBots = max(0, bBots - max(1, bBots / 2)) }
        }

        // Extreme fallback
        return WatchSnapshot(
            connectionStatus: connectionStatus,
            statusMessage: statusMessage.map { Self.clip($0, maxChars: 80) },
            activeHostId: activeHostId,
            hosts: Array(hosts.prefix(5)),
            agents: [],
            worktrees: [],
            bots: [],
            usage: UsageSnapshot(
                providers: Array(usage.providers.prefix(4)),
                stats: usage.stats,
                dailyPoints: [],
                updatedAtMs: usage.updatedAtMs
            ),
            truncatedAgentCount: sortedAgents.count,
            truncatedWorktreeCount: sortedWorktrees.count,
            transportKind: transportKind
        )
    }

    /// Lightweight inline Markdown cleaner safe for Watch summaries, titles, and short labels.
    /// Removes backticks, `**`, paired `__...__` emphasis (without breaking identifiers like `foo__bar`),
    /// and leading `#` heading markers, then collapses whitespace to a single line.
    public static func cleanInlineMarkdown(_ text: String) -> String {
        let normalizedLines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { rawLine -> String in
                var line = rawLine.trimmingCharacters(in: .whitespaces)
                var hashCount = 0
                for ch in line {
                    if ch == "#" { hashCount += 1 } else { break }
                }
                if hashCount > 0, hashCount <= 6 {
                    let afterHashes = line.dropFirst(hashCount)
                    if afterHashes.first == " " {
                        line = afterHashes.dropFirst().trimmingCharacters(in: .whitespaces)
                    }
                }
                return line
            }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        var cleaned = normalizedLines
            .replacingOccurrences(of: "```", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")

        // Strip paired Markdown `__emphasis__` only when not embedded inside a snake_case identifier.
        if cleaned.contains("__"),
           let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])__([^_\n]+?)__(?![A-Za-z0-9_])"#) {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "$1")
        }

        while cleaned.contains("  ") {
            cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func clip(_ text: String, maxChars: Int) -> String {
        let singleLine = cleanInlineMarkdown(text)
        guard singleLine.count > maxChars else { return singleLine }
        return String(singleLine.prefix(max(1, maxChars - 1))) + "…"
    }

    /// Strips basic Markdown markers (`**`, `###`, `__`, backticks) and clips to `maxChars`.
    public static func stripMarkdownAndClip(_ text: String, maxChars: Int) -> String {
        let cleaned = cleanInlineMarkdown(text)
        return clip(cleaned, maxChars: maxChars)
    }
}
