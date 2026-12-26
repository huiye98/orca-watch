import Foundation

/// A single rate-limit / quota window (e.g., 5h session, 7d weekly, monthly).
public struct QuotaWindow: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let usedPercent: Double
    public let windowMinutes: Int?
    public let resetsAtMs: Int64?
    public let resetDescription: String?

    public init(
        id: String,
        label: String,
        usedPercent: Double,
        windowMinutes: Int? = nil,
        resetsAtMs: Int64? = nil,
        resetDescription: String? = nil
    ) {
        self.id = id
        self.label = label
        self.usedPercent = max(0, min(100, usedPercent))
        self.windowMinutes = windowMinutes
        self.resetsAtMs = resetsAtMs
        self.resetDescription = resetDescription
    }

    public var remainingPercent: Double {
        max(0, 100.0 - usedPercent)
    }

    public func resetCountdownLabel(now: Date = Date()) -> String? {
        if let resetsAtMs, resetsAtMs > 0 {
            let target = Date(timeIntervalSince1970: TimeInterval(resetsAtMs) / 1000.0)
            let diff = Int(target.timeIntervalSince(now))
            if diff <= 0 {
                return "即将重置"
            }
            let days = diff / 86400
            let hours = (diff % 86400) / 3600
            let mins = (diff % 3600) / 60
            if days > 0 {
                return "\(days)d\(hours)h 重置"
            } else if hours > 0 {
                return "\(hours)h\(mins)m 重置"
            } else {
                return "\(max(1, mins))m 重置"
            }
        }
        if let desc = resetDescription, !desc.isEmpty {
            return "\(desc) 重置"
        }
        return nil
    }
}

/// Aggregated quota status for one provider (e.g., Antigravity, Cursor, Claude, Codex).
public struct ProviderQuota: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String { provider }
    public let provider: String
    public let displayName: String
    public let status: String
    public let planType: String?
    public let windows: [QuotaWindow]
    public let todayTokens: Int64?
    public let todayCostUsd: Double?
    public let updatedAtMs: Int64?

    public init(
        provider: String,
        displayName: String,
        status: String,
        planType: String? = nil,
        windows: [QuotaWindow] = [],
        todayTokens: Int64? = nil,
        todayCostUsd: Double? = nil,
        updatedAtMs: Int64? = nil
    ) {
        self.provider = provider
        self.displayName = displayName
        self.status = status
        self.planType = planType
        self.windows = windows
        self.todayTokens = todayTokens
        self.todayCostUsd = todayCostUsd
        self.updatedAtMs = updatedAtMs
    }

    public var primaryWindow: QuotaWindow? {
        windows.first
    }
}

public struct DailyUsagePoint: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String { day }
    public let day: String          // YYYY-MM-DD
    public let totalTokens: Int64
    public let outputTokens: Int64

    public init(day: String, totalTokens: Int64, outputTokens: Int64) {
        self.day = day
        self.totalTokens = totalTokens
        self.outputTokens = outputTokens
    }

    public var shortDayLabel: String {
        String(day.suffix(5))
    }
}

public struct AgentStatsSummary: Codable, Equatable, Hashable, Sendable {
    public let totalAgentsSpawned: Int
    public let totalAgentTimeMs: Int64
    public let totalPRsCreated: Int

    public init(totalAgentsSpawned: Int = 0, totalAgentTimeMs: Int64 = 0, totalPRsCreated: Int = 0) {
        self.totalAgentsSpawned = totalAgentsSpawned
        self.totalAgentTimeMs = totalAgentTimeMs
        self.totalPRsCreated = totalPRsCreated
    }

    public var formattedTotalHours: String {
        let hours = Double(totalAgentTimeMs) / 3_600_000.0
        if hours >= 100 {
            return String(format: "%.0fh", hours)
        }
        return String(format: "%.1fh", hours)
    }
}

public struct UsageSnapshot: Codable, Equatable, Sendable {
    public let providers: [ProviderQuota]
    public let stats: AgentStatsSummary?
    public let dailyPoints: [DailyUsagePoint]
    public let cacheReuseRate: Double?
    public let topModel: String?
    public let updatedAtMs: Int64

    public init(
        providers: [ProviderQuota] = [],
        stats: AgentStatsSummary? = nil,
        dailyPoints: [DailyUsagePoint] = [],
        cacheReuseRate: Double? = nil,
        topModel: String? = nil,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.providers = providers
        self.stats = stats
        self.dailyPoints = dailyPoints
        self.cacheReuseRate = cacheReuseRate
        self.topModel = topModel
        self.updatedAtMs = updatedAtMs
    }

    public var activeQuotaProviders: [ProviderQuota] {
        providers.filter { !$0.windows.isEmpty }
    }

    public var apiSpendProviders: [ProviderQuota] {
        providers.filter { ($0.todayTokens ?? 0) > 0 || ($0.todayCostUsd ?? 0) > 0 }
    }
}

public enum TokenFormatter {
    public static func compact(_ count: Int64) -> String {
        let absVal = Double(abs(count))
        let sign = count < 0 ? "-" : ""
        if absVal >= 1_000_000_000 {
            return String(format: "%@%.2fB", sign, absVal / 1_000_000_000)
        } else if absVal >= 1_000_000 {
            return String(format: "%@%.1fM", sign, absVal / 1_000_000)
        } else if absVal >= 1_000 {
            return String(format: "%@%.1fK", sign, absVal / 1_000)
        }
        return "\(count)"
    }
}
