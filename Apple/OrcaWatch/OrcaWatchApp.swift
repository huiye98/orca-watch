import SwiftUI

@main
struct OrcaWatchApp: App {
    @State private var store = WatchSessionStore()

    var body: some Scene {
        WindowGroup {
            WatchRootView(store: store)
        }
    }
}
