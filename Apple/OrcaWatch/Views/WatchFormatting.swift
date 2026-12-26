import Foundation
import SwiftUI

enum WatchFormatting {
    /// Static compact relative time tailored for 42mm Apple Watch screens
    /// (avoids wide localized `Text(..., style: .relative)` strings and per-second redraws).
    static func compactRelativeTime(from date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 60 {
            return "刚刚"
        }
        let mins = elapsed / 60
        if mins < 60 {
            return "\(mins)m"
        }
        let hours = mins / 60
        if hours < 24 {
            return "\(hours)h"
        }
        let days = hours / 24
        return "\(days)d"
    }

    /// Compact freshness footer label (e.g. "刚刚更新" / "3m 前").
    static func freshnessLabel(from date: Date, now: Date = Date()) -> String {
        let compact = compactRelativeTime(from: date, now: now)
        return compact == "刚刚" ? "刚刚更新" : "\(compact) 前"
    }

    /// Unified semantic color for workspace status pills across list and detail views.
    static func workspaceStatusColor(_ status: String) -> Color {
        switch status.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "in-progress", "in_progress": return .green
        case "in-review", "in_review": return .purple
        case "todo": return .gray
        case "completed", "done": return .blue
        default: return .secondary
        }
    }

    /// Unified quota utilization color scale for circular gauges, linear bars, and sub-bucket chips.
    static func quotaColor(usedPercent: Double) -> Color {
        if usedPercent >= 90 { return .red }
        if usedPercent >= 70 { return .orange }
        return .green
    }
}
