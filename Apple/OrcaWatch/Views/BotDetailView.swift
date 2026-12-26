import OrcaCore
import SwiftUI

struct BotDetailView: View {
    let store: WatchSessionStore
    let bot: BotSummary

    @State private var detail: BotDetailPayload?
    @State private var isLoading = false
    @State private var errorMessage: String?

    init(store: WatchSessionStore, bot: BotSummary, initialDetail: BotDetailPayload? = nil) {
        self.store = store
        self.bot = bot
        _detail = State(initialValue: initialDetail)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                headerCard

                if let homeAgent = bot.makeHomeAgentSummary() {
                    NavigationLink(value: WatchRoute.agentDetail(homeAgent)) {
                        HStack(spacing: 5) {
                            Image(systemName: "bubble.left.and.bubble.right.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text("打开 Home 对话")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }

                if isLoading && detail == nil {
                    ProgressView("加载对话与活动…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }

                if let activities = detail?.activities, !activities.isEmpty {
                    activitiesSection(activities)
                }

                if let chats = detail?.chats, !chats.isEmpty {
                    chatsSection(chats)
                } else if detail != nil {
                    Text("暂无历史对话")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 3)
            .padding(.bottom, 16)
        }
        .navigationTitle(bot.name.count <= 10 ? bot.name : "Bot")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await loadDetail() }
                } label: {
                    if isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isLoading)
            }
        }
        .task {
            if detail == nil {
                await loadDetail()
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                BotAvatarView(bot: bot, size: 26)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(bot.name)
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)
                    Text(engineModelLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 2)
            }

            HStack(spacing: 5) {
                Text(botStateLabel)
                    .font(.system(size: 9.5, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(stateColor.opacity(0.22), in: Capsule())
                    .foregroundStyle(stateColor)
                if bot.chatCount > 0 {
                    Text("\(bot.chatCount) 对话")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if !bot.specialty.isEmpty {
                Text(bot.specialty)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func activitiesSection(_ activities: [BotActivityItem]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("近期活动 (\(activities.count))")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 1)

            ForEach(activities) { item in
                BotActivityCard(item: item)
            }
        }
    }

    private func chatsSection(_ chats: [BotChatSummary]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("对话列表 (\(chats.count))")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 1)

            ForEach(chats) { chat in
                if !chat.isClosed {
                    NavigationLink(value: WatchRoute.agentDetail(chat.makeAgentSummary(for: bot))) {
                        BotChatCard(chat: chat, interactive: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    BotChatCard(chat: chat, interactive: false)
                }
            }
        }
    }

    private func loadDetail() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await store.fetchBotDetail(hostId: bot.hostId, botId: bot.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var engineModelLabel: String {
        if let shortModel = bot.shortModelName {
            return "\(bot.compactEngineName) · \(shortModel)"
        }
        return bot.compactEngineName
    }

    private var botStateLabel: String {
        if bot.needsYouCount > 0 {
            return bot.needsYouCount > 1 ? "待处理·\(bot.needsYouCount)" : "待处理"
        }
        if bot.paused { return "已暂停" }
        return bot.state.displayTitle
    }

    private var stateColor: Color {
        if bot.needsYouCount > 0 || bot.state == .needsInput { return .orange }
        if bot.paused { return .gray }
        switch bot.state {
        case .working: return .green
        case .failed: return .red
        case .done, .idle, .unknown: return .teal
        case .stopped: return .gray
        case .needsInput: return .orange
        }
    }
}

private struct BotActivityCard: View {
    let item: BotActivityItem

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: 9.5))
                    .foregroundStyle(accentColor)
                Text(item.title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 2)
                Text(item.statusDisplayLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(accentColor)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if let summary = item.summary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if item.atMs > 0 {
                Text(WatchFormatting.compactRelativeTime(from: item.atDate))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var iconName: String {
        switch item.kind {
        case .inProgress: return "bolt.fill"
        case .completed: return "checkmark.circle.fill"
        case .automation: return "clock.arrow.2.circlepath"
        }
    }

    private var accentColor: Color {
        switch item.kind {
        case .inProgress: return .green
        case .completed:
            let lower = item.status.lowercased()
            if lower.contains("fail") || lower.contains("err") { return .red }
            if lower.contains("interrupt") || lower.contains("stop") { return .orange }
            return .blue
        case .automation:
            return item.status.lowercased() == "failing" ? .red : .purple
        }
    }
}

private struct BotChatCard: View {
    let chat: BotChatSummary
    let interactive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(chat.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(chat.isClosed ? .secondary : .primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if chat.isHome {
                    Text("Home")
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Color.blue.opacity(0.24), in: Capsule())
                        .foregroundStyle(.blue)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if chat.isClosed {
                    Text("已关闭")
                        .font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Color.gray.opacity(0.25), in: Capsule())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 2)
                if interactive {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            if let preview = chat.previewText {
                Text(preview)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if chat.lastActivityAtMs > 0 {
                Text(WatchFormatting.compactRelativeTime(from: chat.lastActivityDate))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(chat.isClosed ? 0.06 : 0.11), in: RoundedRectangle(cornerRadius: 10))
    }
}
