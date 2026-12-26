import OrcaCore
import SwiftUI

struct BotsListView: View {
    let store: WatchSessionStore

    private var attentionBots: [BotSummary] {
        store.snapshot.bots.filter { $0.needsYouCount > 0 }
    }

    private var activeBots: [BotSummary] {
        store.snapshot.bots.filter { $0.needsYouCount == 0 && !$0.paused }
    }

    private var pausedBots: [BotSummary] {
        store.snapshot.bots.filter { $0.needsYouCount == 0 && $0.paused }
    }

    var body: some View {
        List {
            if store.snapshot.connectionStatus == .unpaired {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("尚未绑定 Mac", systemImage: "iphone.and.arrow.forward")
                            .font(.footnote.weight(.semibold))
                        Text("在 iPhone 伴侣 App 配对 Mac Orca 后可查看所有 Bots。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else if store.snapshot.bots.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("暂无 Bots", systemImage: "cpu")
                            .font(.footnote.weight(.medium))
                        Text("点击右上角刷新同步 Orca 中的 Bots 列表。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                if !attentionBots.isEmpty {
                    Section("待处理 (\(attentionBots.count))") {
                        ForEach(attentionBots) { bot in
                            NavigationLink(value: WatchRoute.botDetail(bot)) {
                                BotRowCard(bot: bot)
                            }
                            .listRowBackground(Color.orange.opacity(0.18))
                        }
                    }
                }

                if !activeBots.isEmpty {
                    Section("活跃 Bots (\(activeBots.count))") {
                        ForEach(activeBots) { bot in
                            NavigationLink(value: WatchRoute.botDetail(bot)) {
                                BotRowCard(bot: bot)
                            }
                        }
                    }
                }

                if !pausedBots.isEmpty {
                    Section("已暂停 (\(pausedBots.count))") {
                        ForEach(pausedBots) { bot in
                            NavigationLink(value: WatchRoute.botDetail(bot)) {
                                BotRowCard(bot: bot)
                            }
                        }
                    }
                }
            }

            freshnessFooter
        }
        .listSectionSpacing(.compact)
    }

    private var freshnessFooter: some View {
        Section {
            HStack {
                Text(store.isPhoneReachable ? "iPhone 在线" : "缓存模式")
                    .foregroundStyle(store.isPhoneReachable ? .green : .orange)
                Spacer()
                Text(WatchFormatting.freshnessLabel(from: store.snapshot.generatedAtDate))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 10))
            .listRowBackground(Color.clear)
        }
    }
}

private struct BotRowCard: View {
    let bot: BotSummary

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            BotAvatarView(bot: bot, size: 24)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2.5) {
                // Row 1: Full bot name prioritized; only show compact orange pill when needs attention
                HStack(spacing: 4) {
                    Text(bot.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(bot.paused ? .secondary : .primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 2)
                    if bot.needsYouCount > 0 {
                        Text(bot.needsYouCount > 1 ? "待处理·\(bot.needsYouCount)" : "待处理")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.orange, in: Capsule())
                            .foregroundStyle(.black)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                // Row 2: Compact engine + short model + chats (or paused)
                Text(metaLine)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)

                // Row 3: Specialty single-line preview
                if !bot.specialty.isEmpty {
                    Text(bot.specialty)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var metaLine: String {
        if bot.paused {
            return "\(bot.compactEngineName) · 已暂停"
        }
        var parts: [String] = [bot.compactEngineName]
        if let model = bot.compactModelName {
            parts.append(model)
        }
        if bot.chatCount > 0 {
            parts.append("\(bot.chatCount)对话")
        }
        return parts.joined(separator: " · ")
    }
}

struct BotAvatarView: View {
    let bot: BotSummary
    let size: CGFloat

    private var dotSize: CGFloat {
        size <= 26 ? 7.5 : max(8, size * 0.3)
    }

    var body: some View {
        let style = BotColorPalette.resolve(hex: bot.avatarColor, fallbackSeed: bot.name)
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(style.background)
                .frame(width: size, height: size)
                .overlay(
                    Text(bot.initialCharacter)
                        .font(.system(size: size * 0.48, weight: .bold, design: .rounded))
                        .foregroundStyle(style.foreground)
                )
                .opacity(bot.paused ? 0.55 : 1.0)

            Circle()
                .fill(stateColor)
                .frame(width: dotSize, height: dotSize)
                .overlay(
                    Circle()
                        .stroke(Color.black, lineWidth: 1.3)
                )
                .offset(x: 1, y: 1)
        }
    }

    private var stateColor: Color {
        if bot.needsYouCount > 0 || bot.state == .needsInput { return .orange }
        switch bot.state {
        case .working: return .green
        case .failed: return .red
        case .stopped: return .gray
        case .done, .idle, .unknown: return .teal
        case .needsInput: return .orange
        }
    }
}

enum BotColorPalette {
    struct Style {
        let background: Color
        let foreground: Color
    }

    private static let fallbackHexes = ["#f6e3a1", "#b5e3d8", "#c7d2fe", "#fbcfe8", "#fed7aa", "#bbf7d0"]

    static func resolve(hex: String?, fallbackSeed: String) -> Style {
        if let hex, let rgb = parseHex(hex) {
            return style(for: rgb)
        }
        let hash = abs(fallbackSeed.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) })
        let fallbackHex = fallbackHexes[hash % fallbackHexes.count]
        if let rgb = parseHex(fallbackHex) {
            return style(for: rgb)
        }
        return Style(background: .teal, foreground: .white)
    }

    private static func style(for rgb: (r: Double, g: Double, b: Double)) -> Style {
        let luminance = 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b
        let bg = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        let fg: Color = luminance > 0.62 ? Color.black.opacity(0.84) : .white
        return Style(background: bg, foreground: fg)
    }

    private static func parseHex(_ raw: String) -> (r: Double, g: Double, b: Double)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return (r, g, b)
    }
}
