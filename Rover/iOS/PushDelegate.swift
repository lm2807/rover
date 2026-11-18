import UIKit

/// Hands the iPhone's push token to Rover, which gives it to the rover-slack Worker so it can
/// alert you when a Slack task comes due (see SlackConnector.registerDevice).
final class PushDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var onToken: ((Data) -> Void)?

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { Self.onToken?(deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}
}
