import OrcaCore
import SwiftUI

enum WatchRoute: Hashable {
    case agentDetail(AgentSummary)
    case workspaceDetail(WorkspaceSummary)
    case botDetail(BotSummary)
}

struct WatchRootView: View {
    let store: WatchSessionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Int
    @State private var path: [WatchRoute]
    @State private var previewDetail: AgentDetailPayload?
    @State private var previewBotDetail: BotDetailPayload?
    @State private var showPreviewQuickReply: Bool

    init(store: WatchSessionStore) {
        self.store = store
        let initialTab = Self.initialTab()
        let loadedDetail = Self.loadPreviewDetail()
        let loadedBotDetail = Self.loadPreviewBotDetail()
        var initialPath: [WatchRoute] = []
        var previewQuickReply = false

        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["ORCA_WATCH_SHOW_QUICK_REPLY"] == "1" {
            previewQuickReply = true
        } else if env["ORCA_WATCH_SHOW_DETAIL"] == "1",
                  let agent = Self.resolvePreviewAgent(from: store.snapshot, detail: loadedDetail) {
            initialPath = [.agentDetail(agent)]
        } else if env["ORCA_WATCH_SHOW_BOT_DETAIL"] == "1",
                  let bot = Self.resolvePreviewBot(from: store.snapshot, detail: loadedBotDetail) {
            initialPath = [.botDetail(bot)]
        } else if env["ORCA_WATCH_SHOW_WORKSPACE_DETAIL"] == "1",
                  let workspace = Self.resolvePreviewWorkspace(from: store.snapshot) {
            initialPath = [.workspaceDetail(workspace)]
        }
        #endif

        _selectedTab = State(initialValue: initialTab)
        _path = State(initialValue: initialPath)
        _previewDetail = State(initialValue: loadedDetail)
        _previewBotDetail = State(initialValue: loadedBotDetail)
        _showPreviewQuickReply = State(initialValue: previewQuickReply)
    }

    private var currentNavigationTitle: String {
        switch selectedTab {
        case 1: return "Bots"
        case 2: return "用量"
        default: return "Agents"
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            // Outer NavigationStack + inner horizontal `.page` TabView ensures
            // pushed secondary views hide the top-level page dots cleanly.
            TabView(selection: $selectedTab) {
                AgentListView(store: store)
                    .tag(0)

                BotsListView(store: store)
                    .tag(1)

                UsageDashboardView(store: store)
                    .tag(2)
            }
            .tabViewStyle(.page)
            .navigationTitle(currentNavigationTitle)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let forceUsage = (selectedTab == 2)
                        Task { await store.refresh(forceUsage: forceUsage) }
                    } label: {
                        if store.isRefreshing {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(store.isRefreshing)
                }
            }
            .navigationDestination(for: WatchRoute.self) { route in
                switch route {
                case .agentDetail(let agent):
                    AgentDetailView(
                        store: store,
                        agent: agent,
                        initialDetail: matchedPreviewDetail(for: agent)
                    )
                case .workspaceDetail(let workspace):
                    WorkspaceDetailView(store: store, workspace: workspace)
                case .botDetail(let bot):
                    BotDetailView(
                        store: store,
                        bot: bot,
                        initialDetail: matchedPreviewBotDetail(for: bot)
                    )
                }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await store.refresh(forceUsage: false, userInitiated: false) }
            }
        }
        .sheet(isPresented: $showPreviewQuickReply) {
            QuickReplySheet(
                agentTitle: store.snapshot.agents.first?.workspace ?? "demo-workspace",
                isWorking: true,
                initialDraft: "跑一下单测并汇报结果",
                initialSteerNow: true
            ) { _, _ in }
        }
    }

    private func matchedPreviewDetail(for agent: AgentSummary) -> AgentDetailPayload? {
        guard let previewDetail else { return nil }
        if previewDetail.sessionId == agent.id { return previewDetail }
        if store.snapshot.agents.first?.id == agent.id,
           !store.snapshot.agents.contains(where: { $0.id == previewDetail.sessionId }) {
            return previewDetail
        }
        return nil
    }

    private func matchedPreviewBotDetail(for bot: BotSummary) -> BotDetailPayload? {
        guard let previewBotDetail else { return nil }
        if previewBotDetail.botId == bot.id { return previewBotDetail }
        if store.snapshot.bots.first?.id == bot.id,
           !store.snapshot.bots.contains(where: { $0.id == previewBotDetail.botId }) {
            return previewBotDetail
        }
        return nil
    }

    private static func initialTab() -> Int {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["ORCA_WATCH_INITIAL_TAB"],
           let tab = Int(raw), (0...2).contains(tab) {
            return tab
        }
        #endif
        return 0
    }

    private static func loadPreviewDetail() -> AgentDetailPayload? {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["ORCA_WATCH_SHOW_DETAIL"] == "1",
              let data = UserDefaults.standard.data(forKey: "orca.watch.previewDetail.v1") else {
            return nil
        }
        return try? JSONDecoder().decode(AgentDetailPayload.self, from: data)
        #else
        return nil
        #endif
    }

    private static func loadPreviewBotDetail() -> BotDetailPayload? {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["ORCA_WATCH_SHOW_BOT_DETAIL"] == "1",
              let data = UserDefaults.standard.data(forKey: "orca.watch.previewBotDetail.v1") else {
            return nil
        }
        return try? JSONDecoder().decode(BotDetailPayload.self, from: data)
        #else
        return nil
        #endif
    }

    private static func resolvePreviewAgent(
        from snapshot: WatchSnapshot,
        detail: AgentDetailPayload?
    ) -> AgentSummary? {
        if let detail,
           let matched = snapshot.agents.first(where: { $0.id == detail.sessionId }) {
            return matched
        }
        return snapshot.agents.first
    }

    private static func resolvePreviewBot(
        from snapshot: WatchSnapshot,
        detail: BotDetailPayload?
    ) -> BotSummary? {
        if let detail,
           let matched = snapshot.bots.first(where: { $0.id == detail.botId }) {
            return matched
        }
        return snapshot.bots.first
    }

    private static func resolvePreviewWorkspace(from snapshot: WatchSnapshot) -> WorkspaceSummary? {
        let nonBot = snapshot.worktrees.filter { !$0.isBotHome }
        let candidates = nonBot.isEmpty ? snapshot.worktrees : nonBot
        return candidates.first(where: { snapshot.agents(for: $0).count > 1 })
            ?? candidates.first(where: { $0.agentCount > 1 })
            ?? candidates.first(where: { !snapshot.agents(for: $0).isEmpty })
            ?? candidates.first
    }
}
