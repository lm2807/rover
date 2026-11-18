import UserNotifications

/// Fills in a Slack task's due alert, pushed by the rover-slack Worker. Apple carries only "a Slack
/// task is due" and the task's ID; this fetches the task from the Worker (with the Slack token from
/// the shared Keychain) and shows its title the way Rover's own alerts do. If that doesn't work in
/// time, the alert shows as it came.
final class NotificationService: UNNotificationServiceExtension {
    private nonisolated(unsafe) var deliver: ((UNNotificationContent) -> Void)?
    private nonisolated(unsafe) var content: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        self.content = content
        deliver = contentHandler
        guard request.content.userInfo["source"] as? String == SourceKind.slack.rawValue,
              let item = request.content.userInfo["item"] as? String else { return finish() }
        let id = TaskID(source: .slack, itemID: item)
        nonisolated(unsafe) let unsafeSelf = self
        Task { @MainActor in
            guard let task = try? await SlackConnector().fetch(id) else { return unsafeSelf.finish() }
            let body = [task.due?.time == nil ? "Due today" : "Due now", SourceKind.slack.name, task.container]
                .compactMap { $0 }.joined(separator: " · ")
            unsafeSelf.finish(title: task.title, body: body)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        finish()
    }

    private func finish(title: String? = nil, body: String? = nil) {
        guard let deliver, let content else { return }
        self.deliver = nil
        if let title, let body {
            content.title = title
            content.body = body
        }
        deliver(content)
    }
}
