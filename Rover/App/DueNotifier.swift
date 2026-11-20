import Foundation
import Observation
import UserNotifications
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What Rover asks the system to do about due dates: alerts when tasks come due, and the
/// overdue count on the app icon now and whenever it next goes up (so the iPhone's badge
/// moves on even while Rover isn't running).
nonisolated struct DuePlan: Hashable, Sendable {
    struct Alert: Hashable, Sendable {
        var id: TaskID
        var at: Date
        var title: String
        var body: String
    }

    /// Open tasks past due: an earlier day, or today after their due time.
    var overdue: Int
    /// Soonest first.
    var alerts: [Alert]
    /// The overdue count from each moment it goes up: a due time passing, or the midnight
    /// after a date-only task's day.
    var badges: [Date: Int]
    var open: Set<TaskID>

    /// Tasks with a date but no time are announced at this hour on their day.
    static let dateOnlyHour = 9
    /// iOS keeps at most 64 scheduled notifications per app.
    static let alertLimit = 50
    static let badgeLimit = 14

    init(_ tasks: [DisplayTask], now: Date = .now, calendar: Calendar = .current) {
        let open = tasks.filter { TaskQuery.isOpen($0, slidingAway: []) }.map(\.item)
        let today = CalendarDay.today(calendar: calendar, now: now)
        self.open = Set(open.map(\.id))
        overdue = open.filter { $0.due?.isOverdue(today: today, now: now) ?? false }.count

        alerts = open.compactMap { item -> Alert? in
            // A reminder with its own alarm: Reminders already alerts for it.
            guard let due = item.due, item.alertsItself != true else { return nil }
            let at = due.time ?? calendar.date(bySettingHour: Self.dateOnlyHour, minute: 0, second: 0, of: due.day.date(calendar: calendar))
            guard let at, at > now else { return nil }
            let when = due.time == nil ? "Due today" : "Due now"
            let body = [when, item.source.name, item.reference ?? item.container].compactMap { $0 }.joined(separator: " · ")
            return Alert(id: item.id, at: at, title: item.title, body: body)
        }
        .sorted { ($0.at, $0.title) < ($1.at, $1.title) }
        .prefix(Self.alertLimit).map { $0 }

        // A task with a time counts from that time; one with only a date, from the midnight that ends it.
        var badges: [Date: Int] = [:]
        var count = overdue
        let coming = open.compactMap(\.due).filter { !$0.isOverdue(today: today, now: now) }
            .map { $0.time ?? $0.day.adding(days: 1, calendar: calendar).date(calendar: calendar) }
        let byMoment = Dictionary(grouping: coming) { $0 }
        for moment in byMoment.keys.sorted().prefix(Self.badgeLimit) {
            count += byMoment[moment]!.count
            badges[moment] = count
        }
        self.badges = badges
    }
}

/// Keeps the app icon's overdue count and the due-date notifications in step with the tasks.
/// Both are per device: Rover on the Mac and on iPhone each notify.
@MainActor
@Observable
final class DueNotifier: NSObject {
    var notifyWhenDue = UserDefaults.rover.object(forKey: "notify.due") as? Bool ?? true {
        didSet { UserDefaults.rover.set(notifyWhenDue, forKey: "notify.due"); settingsChanged() }
    }
    var badgeOverdue = UserDefaults.rover.object(forKey: "notify.badge") as? Bool ?? true {
        didSet { UserDefaults.rover.set(badgeOverdue, forKey: "notify.badge"); settingsChanged() }
    }
    /// Whether the system lets Rover notify; settings explains when it doesn't.
    private(set) var authorization: UNAuthorizationStatus = .notDetermined

    /// Shows a task whose notification was clicked.
    @ObservationIgnored var onOpen: (TaskID) -> Void = { _ in }
    /// Sample data never touches notifications, which the installed Rover shares.
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var tasks: [DisplayTask] = []
    @ObservationIgnored private var applied: DuePlan?
    @ObservationIgnored private var applying: Task<Void, Never>?
    /// Wakes Rover when the next task becomes overdue, so the count moves while it's open.
    @ObservationIgnored private var nextChange: Task<Void, Never>?
    private nonisolated static let alertPrefix = "due."
    private nonisolated static let badgePrefix = "badge."

    private var center: UNUserNotificationCenter { .current() }

    init(isLive: Bool) {
        self.isLive = isLive
        super.init()
        if isLive { center.delegate = self }
    }

    /// Asks for permission the first time, then keeps up with the tasks.
    func start() {
        guard isLive else { return }
        Task {
            if notifyWhenDue || badgeOverdue,
               await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
            await checkAuthorization()
            applied = nil
            update(tasks)
        }
    }

    /// Also when the day changes or Rover comes to the front, since "overdue" moves with the clock.
    func update(_ tasks: [DisplayTask]) {
        self.tasks = tasks
        let plan = DuePlan(tasks)
        #if os(macOS)
        NSApp?.dockTile.badgeLabel = badgeOverdue && plan.overdue > 0 ? "\(plan.overdue)" : nil
        #endif
        guard plan != applied else { return }
        applied = plan
        nextChange?.cancel()
        if let next = plan.badges.keys.min() {
            nextChange = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(next.timeIntervalSinceNow, 0) + 1))
                guard !Task.isCancelled, let self else { return }
                update(self.tasks)
            }
        }
        guard isLive else { return }
        let previous = applying
        applying = Task {
            await previous?.value
            await apply(plan)
        }
    }

    /// Waits until the badge and notifications match the last update, for a background wake-up
    /// that has to finish before iOS suspends Rover again.
    func settle() async {
        await applying?.value
    }

    func checkAuthorization() async {
        guard isLive else { return }
        authorization = await center.notificationSettings().authorizationStatus
    }

    private func settingsChanged() {
        applied = nil
        if (notifyWhenDue || badgeOverdue) && authorization == .notDetermined { start() } else { update(tasks) }
    }

    private func apply(_ plan: DuePlan) async {
        var wanted: [UNNotificationRequest] = []
        if notifyWhenDue {
            wanted += plan.alerts.map { alert in
                let content = UNMutableNotificationContent()
                content.title = alert.title
                content.body = alert.body
                content.sound = .default
                content.threadIdentifier = alert.id.source.rawValue
                content.userInfo = ["source": alert.id.source.rawValue, "item": alert.id.itemID]
                return UNNotificationRequest(identifier: Self.alertPrefix + alert.id.description, content: content,
                                             trigger: Self.trigger(at: alert.at))
            }
        }
        #if os(iOS)
        // Badge-only notifications show nothing; they just set the count at midnight.
        if badgeOverdue {
            wanted += plan.badges.map { at, count in
                let content = UNMutableNotificationContent()
                content.badge = count as NSNumber
                return UNNotificationRequest(identifier: Self.badgePrefix + "\(Int(at.timeIntervalSince1970))", content: content,
                                             trigger: Self.trigger(at: at))
            }
        }
        try? await center.setBadgeCount(badgeOverdue ? plan.overdue : 0)
        #endif

        let ids = Set(wanted.map(\.identifier))
        let stale = await center.pendingNotificationRequests().map(\.identifier)
            .filter { Self.isOurs($0) && !ids.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        // Alerts already shown for tasks since completed (or with notifications turned off).
        let done = await center.deliveredNotifications().filter { note in
            guard let id = Self.taskID(note.request.content.userInfo) else { return false }
            return !notifyWhenDue || !plan.open.contains(id)
        }
        center.removeDeliveredNotifications(withIdentifiers: done.map(\.request.identifier))
        // Adding an identifier that's already scheduled replaces it.
        for request in wanted { try? await center.add(request) }
    }

    private nonisolated static func trigger(at date: Date) -> UNCalendarNotificationTrigger {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
    }

    private nonisolated static func isOurs(_ identifier: String) -> Bool {
        identifier.hasPrefix(alertPrefix) || identifier.hasPrefix(badgePrefix)
    }

    private nonisolated static func taskID(_ info: [AnyHashable: Any]) -> TaskID? {
        guard let source = (info["source"] as? String).flatMap(SourceKind.init(rawValue:)), let item = info["item"] as? String else { return nil }
        return TaskID(source: source, itemID: item)
    }
}

// The completion-handler forms, not the async ones: an async delegate method hands its
// completion back to the system off the main thread, and on iPhone UIKit then aborts
// (tapping a notification crashed Rover).
extension DueNotifier: UNUserNotificationCenterDelegate {
    /// Shown even while Rover is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        if let id = Self.taskID(response.notification.request.content.userInfo) {
            Task { @MainActor in onOpen(id) }
        }
        completionHandler()
    }
}
