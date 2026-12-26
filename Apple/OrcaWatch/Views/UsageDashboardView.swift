import Charts
import OrcaCore
import SwiftUI

struct UsageDashboardView: View {
    let store: WatchSessionStore

    private var usage: UsageSnapshot {
        store.snapshot.usage
    }

    private var lastUpdatedDate: Date {
        if usage.updatedAtMs > 0 {
            return Date(timeIntervalSince1970: TimeInterval(usage.updatedAtMs) / 1000.0)
        }
        return store.snapshot.generatedAtDate
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                if usage.activeQuotaProviders.isEmpty && usage.apiSpendProviders.isEmpty && usage.stats == nil {
                    emptyUsageCard
                } else {
                    if !usage.activeQuotaProviders.isEmpty {
                        ForEach(usage.activeQuotaProviders) { provider in
                            ProviderQuotaCard(provider: provider)
                        }
                    }

                    if !usage.apiSpendProviders.isEmpty {
                        apiSpendCard
                    }

                    if !usage.dailyPoints.isEmpty {
                        dailyChartCard
                    }

                    if let stats = usage.stats {
                        statsSummaryCard(stats)
                    }
                }

                usageFooter
            }
            .padding(.horizontal, 3)
            .padding(.bottom, 16)
        }
    }

    private var usageFooter: some View {
        HStack {
            Text(store.isPhoneReachable ? "iPhone 在线" : "缓存模式")
                .foregroundStyle(store.isPhoneReachable ? .green : .orange)
            Spacer()
            Text("上次更新：\(WatchFormatting.compactRelativeTime(from: lastUpdatedDate))")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 9.5))
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private var emptyUsageCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("暂无用量数据", systemImage: "gauge.medium")
                .font(.footnote.weight(.semibold))
            Text("请确保 iPhone 已连接 Mac Orca，然后点击右上角刷新。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var apiSpendCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("今日 API 消耗")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)

            ForEach(usage.apiSpendProviders) { provider in
                HStack {
                    Text(provider.displayName)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    if let tokens = provider.todayTokens {
                        Text(TokenFormatter.compact(tokens))
                            .font(.system(size: 10.5).monospacedDigit())
                    }
                    if let cost = provider.todayCostUsd {
                        Text(String(format: "$%.2f", cost))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var dailyChartCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("近 7 天消耗趋势")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Chart(usage.dailyPoints) { point in
                BarMark(
                    x: .value("日期", point.shortDayLabel),
                    y: .value("Tokens", point.totalTokens)
                )
                .foregroundStyle(.blue.gradient)
                .cornerRadius(3)
            }
            .chartYAxis(.hidden)
            .frame(height: 60)
        }
        .padding(7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func statsSummaryCard(_ stats: AgentStatsSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Orca 累计战绩")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("\(stats.totalAgentsSpawned)")
                        .font(.headline.monospacedDigit())
                    Text("启动 Agent")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1.5) {
                    Text(stats.formattedTotalHours)
                        .font(.headline.monospacedDigit())
                    Text("累计运行")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ProviderQuotaCard: View {
    let provider: ProviderQuota

    private var extraWindows: [QuotaWindow] {
        provider.windows.count > 2 ? Array(provider.windows.dropFirst(2)) : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(provider.displayName)
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if let plan = provider.planType {
                    Text(plan)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Compact circular gauges for the top 2 windows side-by-side
            if provider.windows.count >= 2 {
                HStack(spacing: 6) {
                    ForEach(provider.windows.prefix(2)) { win in
                        CompactRingGauge(window: win)
                    }
                }
            } else if let first = provider.windows.first {
                CompactLinearQuotaRow(window: first)
            }

            // Distinct sub-buckets (e.g. 3P Models) rendered as ultra-compact chips so
            // the next provider card (e.g. Cursor) remains cleanly visible on 42mm first screen.
            if !extraWindows.isEmpty {
                if extraWindows.count <= 2 {
                    HStack(spacing: 4) {
                        ForEach(extraWindows) { win in
                            CompactSubBucketChip(window: win)
                        }
                    }
                } else {
                    VStack(spacing: 4) {
                        ForEach(extraWindows) { win in
                            CompactLinearQuotaRow(window: win)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 5.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct CompactRingGauge: View {
    let window: QuotaWindow

    var body: some View {
        VStack(spacing: 1.5) {
            Gauge(value: window.usedPercent, in: 0...100) {
                EmptyView()
            } currentValueLabel: {
                Text("\(Int(window.usedPercent.rounded()))%")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(WatchFormatting.quotaColor(usedPercent: window.usedPercent))
            .scaleEffect(0.9)
            .frame(height: 44)

            Text(window.label)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if let reset = window.resetCountdownLabel() {
                Text(reset)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct CompactSubBucketChip: View {
    let window: QuotaWindow

    private var color: Color {
        WatchFormatting.quotaColor(usedPercent: window.usedPercent)
    }

    private var compactLabel: String {
        var text = window.label
        text = text.replacingOccurrences(of: "Claude and GPT models", with: "3P", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "3P Models", with: "3P", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "Gemini Models", with: "Gemini", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "Five Hour", with: "5h", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "Weekly", with: "周", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "Monthly", with: "月", options: .caseInsensitive)
        text = text.replacingOccurrences(of: " · ", with: " ")
        return text
    }

    var body: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(compactLabel)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 2)
            Text("\(Int(window.usedPercent.rounded()))%")
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2.5)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct CompactLinearQuotaRow: View {
    let window: QuotaWindow

    private var barColor: Color {
        WatchFormatting.quotaColor(usedPercent: window.usedPercent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack {
                Text(window.label)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Text("\(Int(window.usedPercent.rounded()))%")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(barColor)
            }
            ProgressView(value: window.usedPercent, total: 100)
                .tint(barColor)
            if let reset = window.resetCountdownLabel() {
                Text(reset)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
    }
}
