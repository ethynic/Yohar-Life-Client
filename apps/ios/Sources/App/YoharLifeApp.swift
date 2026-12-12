import SwiftUI
import UserNotifications

@main
struct YoharLifeApp: App {
    @UIApplicationDelegateAdaptor(YoharLifeAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var workspace = Workspace(store: .applicationSupport(), reminders: TaskReminders(),
                                             models: TaskModelSettings(keyStore: TaskModelKeychain()))

    var body: some Scene {
        WindowGroup {
            RootView(workspace: workspace)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { workspace.refreshReminders() }
                }
        }
    }
}

final class YoharLifeAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
