import BackgroundTasks
import UIKit

/// Hands the iPhone's push token to Rover, which gives it to the rover-slack Worker so it can
/// alert you when a Slack task comes due (see SlackConnector.registerDevice).
///
/// It also handles being woken in the background, so the badge stays right while Rover is
/// suspended: by the Worker's silent push when a task changes elsewhere (a Slack task, or a
/// reminder or Jira issue Rover on the Mac saw), and now and then by background refresh, for
/// what neither of those sees (a Jira issue changed while the Mac sleeps).
final class PushDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var onToken: ((Data) -> Void)?
    /// Fetches every source and updates the badge (AppModel.catchUp).
    @MainActor static var onWake: (() async -> Void)?

    private static let refreshTask = (Bundle.main.bundleIdentifier ?? "rover") + ".refresh"

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Has to be registered before launching finishes.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTask, using: .main) { task in
            MainActor.assumeIsolated { Self.handle(task) }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { Self.onToken?(deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    /// The Worker's silent push. iOS gives about 30 seconds, then suspends Rover again.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        nonisolated(unsafe) let done = completionHandler
        MainActor.assumeIsolated {
            guard let wake = Self.onWake else { return done(.noData) }
            Task { @MainActor in
                await wake()
                done(.newData)
            }
        }
    }

    /// Asks iOS for a background refresh in half an hour or so (iOS picks the time, if at all).
    @MainActor static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor private static func handle(_ task: BGTask) {
        scheduleRefresh()
        nonisolated(unsafe) let task = task
        let work = Task { @MainActor in
            await onWake?()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}
