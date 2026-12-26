import SwiftUI

@main
struct OrcaCompanionApp: App {
    @State private var coordinator = CompanionCoordinator()

    var body: some Scene {
        WindowGroup {
            CompanionRootView(coordinator: coordinator)
        }
    }
}
