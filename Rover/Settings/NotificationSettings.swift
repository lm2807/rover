import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Due-date notifications and the overdue count on the app icon. Set on each device.
struct NotificationsSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    #if os(macOS)
    private let icon = "Dock icon"
    private let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")!
    #else
    private let icon = "app icon"
    private let settingsURL = URL(string: UIApplication.openNotificationSettingsURLString)!
    #endif

    var body: some View {
        @Bindable var notifier = app.notifier
        Section {
            Toggle("Notify me when a task is due", isOn: $notifier.notifyWhenDue)
            Toggle("Show the number of overdue tasks on the \(icon)", isOn: $notifier.badgeOverdue)
            if notifier.authorization == .denied {
                Text("Notifications are turned off for Rover in System Settings.")
                    .font(.caption).foregroundStyle(Theme.overdue)
                Button("Open Notification Settings…") { openURL(settingsURL) }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Tasks with a due time notify then; tasks with only a date notify at 9 AM that day. Reminders that have their own alert are left to Reminders.")
        }
        .task { await notifier.checkAuthorization() }
    }
}
