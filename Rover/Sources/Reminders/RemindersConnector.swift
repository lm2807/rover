import EventKit
import Foundation
import Observation

/// Apple Reminders through EventKit, on this Mac. macOS has no narrower
/// permission than full access for reminders, so Rover asks for that, and
/// only after you choose Connect. The "Slack" list is left out: its reminders
/// are Slack tasks (see SlackConnector).
@MainActor
@Observable
final class RemindersConnector: SourceConnector {
    let kind = SourceKind.reminders

    /// Rover follows Reminders (the user chose Connect and hasn't disconnected).
    private(set) var enabled: Bool
    private(set) var authorization: EKAuthorizationStatus
    /// Lists the user chose to leave out, by calendar identifier.
    private(set) var excludedLists: Set<String>
    /// Called when Reminders changes, in Rover or elsewhere.
    var onChange: (() -> Void)?

    private let store = EKEventStore()
    private let defaults: UserDefaults
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(defaults: UserDefaults = .rover) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "reminders.enabled")
        excludedLists = Set(defaults.stringArray(forKey: "reminders.excluded") ?? [])
        authorization = EKEventStore.authorizationStatus(for: .reminder)
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }

    static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!

    var connection: ConnectionState {
        guard enabled else { return .notConnected }
        switch authorization {
        case .fullAccess:
            let lists = calendars
            let shown = lists.filter { !excludedLists.contains($0.calendarIdentifier) }.count
            return .connected(account: shown == lists.count ? "All lists on this Mac" : "\(shown) of \(lists.count) lists")
        case .notDetermined:
            return .notConnected
        default:
            return .needsAttention(Self.deniedMessage)
        }
    }

    static let deniedMessage = "Rover doesn't have access to Reminders. Turn it on in System Settings › Privacy & Security › Reminders."

    func connect() async throws {
        do {
            let granted = try await store.requestFullAccessToReminders()
            authorization = EKEventStore.authorizationStatus(for: .reminder)
            guard granted else { throw SourceError.forbidden(Self.deniedMessage) }
        } catch let error as SourceError {
            throw error
        } catch {
            throw SourceError.server("Rover couldn't ask for Reminders access: \(error.localizedDescription)")
        }
        enabled = true
        defaults.set(true, forKey: "reminders.enabled")
    }

    /// Stops reading Reminders. macOS keeps the permission until you turn it off in System Settings.
    func disconnect() {
        enabled = false
        defaults.set(false, forKey: "reminders.enabled")
    }

    /// Re-reads the permission (the user may have changed it in System Settings).
    func refreshAuthorization() {
        authorization = EKEventStore.authorizationStatus(for: .reminder)
    }

    struct ReminderList: Identifiable, Hashable {
        var id: String
        var title: String
        /// The account it lives in (iCloud, Exchange, On My Mac…).
        var account: String
        var isWritable: Bool
        var isIncluded: Bool
    }

    var allLists: [ReminderList] {
        guard authorization == .fullAccess else { return [] }
        return calendars
            .map { ReminderList(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "Other",
                                isWritable: $0.allowsContentModifications,
                                isIncluded: !excludedLists.contains($0.calendarIdentifier)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func setIncluded(_ included: Bool, lists ids: [String]) {
        if included { excludedLists.subtract(ids) } else { excludedLists.formUnion(ids) }
        defaults.set(Array(excludedLists), forKey: "reminders.excluded")
    }

    // MARK: - Reading

    /// Every list but Slack's.
    private var calendars: [EKCalendar] {
        store.calendars(for: .reminder).filter { !SlackReminderImport.isSlackList($0) }
    }

    private func requireAccess() throws {
        refreshAuthorization()
        guard authorization == .fullAccess else { throw SourceError.unauthorized(.reminders, Self.deniedMessage) }
    }

    func fetchAll() async throws -> [TaskItem] {
        try requireAccess()
        let calendars = calendars.filter { !excludedLists.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        let open = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
        let done = store.predicateForCompletedReminders(withCompletionDateStarting: .now.addingTimeInterval(-14 * 24 * 3600),
                                                        ending: .now, calendars: calendars)
        return await Self.reminders(in: store, matching: open) + Self.reminders(in: store, matching: done)
    }

    nonisolated private static func reminders(in store: EKEventStore, matching predicate: NSPredicate) async -> [TaskItem] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: (reminders ?? []).map(item(from:)))
            }
        }
    }

    func fetch(_ id: TaskID) async throws -> TaskItem? {
        try requireAccess()
        return (store.calendarItem(withIdentifier: id.itemID) as? EKReminder).map(Self.item(from:))
    }

    nonisolated static func item(from reminder: EKReminder) -> TaskItem {
        let writable = reminder.calendar?.allowsContentModifications ?? false
        let readOnly = Support.no("This Reminders list is read-only.")
        return TaskItem(
            id: TaskID(source: .reminders, itemID: reminder.calendarItemIdentifier),
            title: reminder.title ?? "",
            isCompleted: reminder.isCompleted,
            completedAt: reminder.completionDate,
            due: due(from: reminder.dueDateComponents),
            container: reminder.calendar?.title,
            containerID: reminder.calendar?.calendarIdentifier,
            notes: reminder.notes.map(Markdown.escape).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 },
            openURL: URL(string: "x-apple-reminderkit://REMCDReminder/\(reminder.calendarItemIdentifier)"),
            sourceUpdatedAt: reminder.lastModifiedDate,
            alertsItself: reminder.hasAlarms ? true : nil,
            capabilities: Capabilities(complete: writable ? .yes : readOnly, editTitle: writable ? .yes : readOnly,
                                       editDue: writable ? .yes : readOnly, dueTime: true,
                                       editAssignee: .no("Reminders can't be assigned to people."))
        )
    }

    nonisolated static func due(from components: DateComponents?) -> Due? {
        guard let components, let year = components.year, let month = components.month, let day = components.day else { return nil }
        let calendarDay = CalendarDay(year: year, month: month, day: day)
        guard components.hour != nil else { return Due(day: calendarDay) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = components.timeZone ?? .current
        return Due(day: calendarDay, time: calendar.date(from: components))
    }

    /// With the time zone, as the Reminders app saves them.
    nonisolated static func components(for due: Due) -> DateComponents {
        guard let time = due.time else { return due.day.components }
        return Calendar.current.dateComponents([.timeZone, .year, .month, .day, .hour, .minute], from: time)
    }

    /// Where an alarm goes when its reminder's due date moves: with it, by as much, or to the new
    /// time when there wasn't one. The Reminders app shows a reminder at its alarm's time, so a due
    /// date moved without its alarm still shows the old one there.
    nonisolated static func moved(alarm: Date, from old: Due?, to new: Due, calendar: Calendar = .current) -> Date {
        if let from = old?.time, let to = new.time { return alarm.addingTimeInterval(to.timeIntervalSince(from)) }
        if let to = new.time { return to }
        // To a day without a time: the same time of day, as many days later.
        let fromDay = old?.day.date(calendar: calendar) ?? calendar.startOfDay(for: alarm)
        let days = calendar.dateComponents([.day], from: fromDay, to: new.day.date(calendar: calendar)).day ?? 0
        return calendar.date(byAdding: .day, value: days, to: alarm) ?? alarm
    }

    // MARK: - Writing

    func apply(_ change: TaskChange, to item: TaskItem) async throws -> TaskItem {
        try requireAccess()
        guard let reminder = store.calendarItem(withIdentifier: item.id.itemID) as? EKReminder else {
            throw SourceError.notFound("This reminder no longer exists.")
        }
        if let title = change.title { reminder.title = title }
        if let due = change.due {
            let old = Self.due(from: reminder.dueDateComponents)
            reminder.dueDateComponents = due.value.map(Self.components(for:))
            // Alarms at a set time move with the due date, or go with it.
            for alarm in reminder.alarms ?? [] {
                guard let at = alarm.absoluteDate else { continue }
                reminder.removeAlarm(alarm)
                if let new = due.value { reminder.addAlarm(EKAlarm(absoluteDate: Self.moved(alarm: at, from: old, to: new))) }
            }
        }
        if let completed = change.completed { reminder.isCompleted = completed }
        do {
            try store.save(reminder, commit: true)
        } catch {
            store.reset()
            throw SourceError.server("Reminders didn't save the change: \(error.localizedDescription)")
        }
        return Self.item(from: reminder)
    }

    func createTargets() async throws -> [CreateTarget] {
        try requireAccess()
        let defaultID = store.defaultCalendarForNewReminders()?.calendarIdentifier
        return calendars
            .filter(\.allowsContentModifications)
            .sorted { ($0.calendarIdentifier == defaultID ? 0 : 1, $0.title) < ($1.calendarIdentifier == defaultID ? 0 : 1, $1.title) }
            .map { CreateTarget(source: .reminders, id: $0.calendarIdentifier, name: $0.title) }
    }

    func createForm(for target: CreateTarget, kindID: String?) async throws -> CreateForm {
        var form = CreateForm(supportsDue: true, supportsDueTime: true)
        if excludedLists.contains(target.id) { form.note = "This list is hidden in Rover's settings, so the reminder won't show here." }
        return form
    }

    func create(_ task: NewTask) async throws -> TaskItem {
        try requireAccess()
        guard let calendar = store.calendar(withIdentifier: task.target.id) else {
            throw SourceError.notFound("That Reminders list no longer exists.")
        }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = calendar
        reminder.title = task.title
        reminder.dueDateComponents = task.due.map(Self.components(for:))
        reminder.notes = task.notes
        reminder.url = task.link
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw SourceError.server("Reminders didn't create it: \(error.localizedDescription)")
        }
        return Self.item(from: reminder)
    }
}
