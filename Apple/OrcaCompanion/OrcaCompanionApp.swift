import SwiftUI
import UIKit

final class CompanionAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Ensure WCSession delegate is attached and activated as early as possible,
        // including when iOS wakes the companion app silently in the background for a Watch command.
        _ = CompanionCoordinator.shared
        return true
    }
}

@main
struct OrcaCompanionApp: App {
    @UIApplicationDelegateAdaptor(CompanionAppDelegate.self) private var appDelegate
    @State private var coordinator = CompanionCoordinator.shared

    var body: some Scene {
        WindowGroup {
            CompanionRootView(coordinator: coordinator)
        }
    }
}
