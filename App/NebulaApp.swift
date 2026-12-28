import AppShell
import MLXBackend
import SwiftUI
import UIKit

@main
struct NebulaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup { NebulaRootView(app: .shared) }
    }
}

extension AppModel {
    /// One model for the app and for App Intents, which may start before any window exists.
    static let shared = AppModel(backends: [MLXInferenceBackend()])
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// iOS wakes the app here when model downloads finish while it is closed.
    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void
    ) {
        nonisolated(unsafe) let finish = completionHandler  // Only ever called on the main queue.
        AppModel.shared.backgroundDownloadsFinished { finish() }
    }
}
