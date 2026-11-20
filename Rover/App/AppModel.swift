import Foundation
import Network
import Observation
import SwiftUI

/// What the window is showing. One window, so one of these.
@MainActor
@Observable
final class UIState {
    var view: TaskView = .all
    var source: SourceKind?
    var search = ""
    var selection: TaskID?
    var editing: TaskID?
    var creating: CreateRequest?
    var focusSearch = false
    /// The window is wide enough for the horizontal layout (set by MainView).
    var isWide = false
    /// Index into `TextScale.steps`; remembered between launches.
    var textSizeIndex: Int {
        get { storedTextSize }
        // Clamped here, not in a didSet: in an @Observable class, assigning a
        // property from its own didSet calls the setter again, forever.
        set {
            storedTextSize = min(max(newValue, 0), TextScale.steps.count - 1)
            UserDefaults.rover.set(storedTextSize, forKey: "textSize")
        }
    }
    private var storedTextSize: Int = {
        let defaults = UserDefaults.rover
        let saved = defaults.object(forKey: "textSize") == nil ? TextScale.defaultIndex : defaults.integer(forKey: "textSize")
        return min(max(saved, 0), TextScale.steps.count - 1)
    }()
    var textScale: CGFloat { TextScale.steps[textSizeIndex] }

    /// The horizontal layout's sidebar; remembered between launches.
    var showsSidebar = UserDefaults.rover.object(forKey: "showsSidebar") == nil || UserDefaults.rover.bool(forKey: "showsSidebar") {
        didSet { UserDefaults.rover.set(showsSidebar, forKey: "showsSidebar") }
    }
    /// A short confirmation after a create ("Created in Jira").
    var toast: String?
    /// Comments being written, by task: kept outside the row, which the list may rebuild.
    var commentDrafts: [TaskID: String] = [:]

    struct CreateRequest: Identifiable, Hashable {
        let id = UUID()
        var source: SourceKind?
    }

    var query: TaskQuery { TaskQuery(view: view, source: source, search: search) }

    func showToast(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(3))
            if toast == message { toast = nil }
        }
    }
}

/// Builds the sources and store, and keeps them fresh: on launch, every few
/// minutes while Rover is open, when the network comes back, and right away
/// when Reminders changes. Jira and Slack don't push changes to Rover, so
/// their updates appear on the next refresh.
@MainActor
@Observable
final class AppModel {
    let store: TaskStore
    let ui = UIState()
    let jira: JiraConnector?
    let slack: SlackConnector?
    let reminders: RemindersConnector?
    #if os(macOS)
    /// Where Tinycast's "Add Rover Task" sends new tasks, while Rover is open.
    let inbox: TaskInbox?
    let window = WindowController()
    #endif
    let isSample: Bool
    /// The overdue count on the app icon and notifications when tasks come due.
    let notifier: DueNotifier
    /// Connection settings shared with Rover on your other devices.
    @ObservationIgnored private let cloud = CloudSettings()

    /// Minutes between automatic refreshes; 0 for manual only.
    var refreshMinutes: Int {
        didSet {
            UserDefaults.rover.set(refreshMinutes, forKey: "refreshMinutes")
            scheduleRefresh()
        }
    }

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var remindersDebounce: Task<Void, Never>?
    @ObservationIgnored private var slackDebounce: Task<Void, Never>?

    init() {
        let defaults = UserDefaults.rover
        refreshMinutes = defaults.object(forKey: "refreshMinutes") as? Int ?? 5
        if LaunchOptions.sampleData {
            isSample = true
            let samples = LaunchOptions.noSources ? [] : SampleData.connectors()
            store = TaskStore(connectors: samples, persistence: nil)
            jira = nil
            slack = nil
            reminders = nil
        } else {
            isSample = false
            let jira = JiraConnector()
            let slack = SlackConnector(movesReminders: true)
            let reminders = RemindersConnector()
            self.jira = jira
            self.slack = slack
            self.reminders = reminders
            store = TaskStore(connectors: [jira, slack, reminders], persistence: Persistence(url: Persistence.defaultURL))
            // The message shortcut moved from Socket Mode on the Mac to the rover-slack Worker, and
            // Slack tasks from Slack Lists to Reminders; settings for those aren't used anymore.
            Keychain.delete("slack-app-token")
            for key in ["slack.shortcutList", "slack.lists", "slack.autoAssign", "slack.knownItems"] {
                UserDefaults.rover.removeObject(forKey: key)
            }
        }
        notifier = DueNotifier(isLive: !isSample && !LaunchOptions.isTesting)
        #if os(macOS)
        let port = LaunchOptions.apiPort ?? (isSample ? nil : LocalHTTP.defaultPort)
        let store = store
        inbox = port.map { TaskInbox(store: store, port: $0) }
        window.textScale = { [ui] in ui.textScale }
        #endif
        reminders?.onChange = { [weak self] in self?.remindersChanged() }
        slack?.onLiveChange = { [weak self] in self?.slackChanged() }
        if !isSample { RoverServices.appStore = store }
        if let view = LaunchOptions.view { ui.view = view }
        notifier.onOpen = { [weak self] id in self?.show(id) }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.store.isOnline = online }
        }
        pathMonitor.start(queue: .main)

        guard !LaunchOptions.isTesting else { return }
        if !isSample {
            cloud.onChange = { [weak self] keys in self?.settingsChangedElsewhere(keys) }
            cloud.start()
        }
        #if os(macOS)
        inbox?.start()
        #else
        // Set before a push can arrive, even when iOS launched Rover in the background for one.
        if !isSample { PushDelegate.onWake = { [weak self] in await self?.catchUp() } }
        #endif
        watchDueDates()
        Task {
            if LaunchOptions.sampleStates { await seedSampleStates() }
            pickUpTokens()
            await store.refresh()
            applyLaunchSelection()
            // Launched in the background to catch up (see catchUp): becameActive opens it if Rover comes to the front.
            if !isInBackground { slack?.goLive() }
            registerForPushes()
        }
        scheduleRefresh()
    }

    func refresh() {
        pickUpTokens()
        Task { await store.refresh() }
    }

    /// A connection made, changed or removed in Rover on another device.
    private func settingsChangedElsewhere(_ keys: Set<String>) {
        var sources: [SourceKind] = []
        if keys.contains(where: { $0.hasPrefix("jira.") }) { jira?.reloadSettings(); sources.append(.jira) }
        if keys.contains(where: { $0.hasPrefix("slack.") }) { slack?.reloadSettings(); sources.append(.slack) }
        guard !sources.isEmpty else { return }
        Task { await store.refresh(sources) }
    }

    /// iCloud Keychain can bring a token after the settings that go with it, so a source
    /// that's set up but has no token looks again before each refresh.
    private func pickUpTokens() {
        if let jira, !jira.connection.isConnected, UserDefaults.rover.string(forKey: "jira.site") != nil { jira.reloadSettings() }
        if let slack, !slack.connection.isConnected, UserDefaults.rover.string(forKey: "slack.workspace") != nil { slack.reloadSettings() }
    }

    /// When the app comes back to the front, catch up if it's been a while.
    func becameActive() {
        slack?.goLive()
        // Slack connected since launch, or registering didn't work then.
        if !UserDefaults.rover.bool(forKey: SlackConnector.pushesKey) { registerForPushes() }
        notifier.update(store.tasks)
        Task { await notifier.checkAuthorization() }
        if let last = store.lastSync, Date.now.timeIntervalSince(last) < 60 { return }
        refresh()
    }

    /// Keeps the overdue badge and due notifications current as tasks change and days pass.
    private func watchDueDates() {
        notifier.start()
        Task { [store, notifier] in
            for await tasks in Observations({ store.tasks }) { notifier.update(tasks) }
        }
        #if os(macOS)
        // Rover on the iPhone sleeps in the background, so its badge can't see a reminder or Jira issue
        // change: when one does here, the Worker wakes it to look. Slack tasks it already wakes it for.
        Task { [store, slack] in
            var last: Set<String>?
            for await tasks in Observations({ store.tasks }) {
                let open = Set(tasks.filter { $0.id.source != .slack && TaskQuery.isOpen($0, slidingAway: []) }
                    .map { "\($0.id) \(String(describing: $0.item.due))" })
                defer { last = open }
                guard let last, last != open else { continue }
                await slack?.wakeOtherDevices()
            }
        }
        #endif
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self.map { $0.notifier.update($0.store.tasks) } }
        }
    }

    /// A task from a clicked notification: shown in the list, whatever it was filtered to.
    private func show(_ id: TaskID) {
        #if os(macOS)
        NSApp.activate()
        #endif
        if let task = store.task(id), !ui.query.matches(task) || ui.view == .completed || ui.view == .upcoming {
            ui.view = .all
            ui.source = nil
            ui.search = ""
        }
        ui.selection = id
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        guard refreshMinutes > 0 else { return }
        let interval = refreshMinutes
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval * 60))
                guard !Task.isCancelled else { return }
                self?.pickUpTokens()
                await self?.store.refresh()
            }
        }
    }

    /// On iPhone, asks Apple for a push token each launch (it can change); the Worker uses it to
    /// alert when a Slack task comes due while Rover isn't running.
    private func registerForPushes() {
        #if os(iOS)
        guard let slack, slack.connection.isConnected else { return }
        PushDelegate.onToken = { [weak slack] token in
            Task { await slack?.registerDevice(token) }
        }
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    /// On iPhone the live connection closes while Rover is in the background; becameActive reopens it.
    func wentToBackground() {
        slack?.stopLive()
        store.flush()
        #if os(iOS)
        PushDelegate.scheduleRefresh()
        #endif
    }

    /// Woken in the background (a silent push from the Worker, or background refresh): fetches every
    /// source and sets the badge to match, before iOS suspends Rover again.
    func catchUp() async {
        pickUpTokens()
        await store.refresh()
        // A refresh already running (a launch in the background starts one) finishes on its own.
        let deadline = Date.now.addingTimeInterval(20)
        while store.isSyncing, Date.now < deadline { try? await Task.sleep(for: .milliseconds(200)) }
        notifier.update(store.tasks)
        await notifier.settle()
        store.flush()
    }

    private var isInBackground: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }

    private func remindersChanged() {
        remindersDebounce?.cancel()
        remindersDebounce = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await store.refresh([.reminders])
        }
    }

    /// The Worker said a Slack task changed (on this device or another), or the live connection was just made.
    private func slackChanged() {
        slackDebounce?.cancel()
        slackDebounce = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await store.refresh([.slack])
        }
    }

    private func applyLaunchSelection() {
        if let needle = LaunchOptions.select,
           let task = store.tasks.first(where: { $0.item.title.localizedCaseInsensitiveContains(needle) }) {
            ui.selection = task.id
        }
        if let needle = LaunchOptions.demoToggle,
           let task = store.tasks.first(where: { $0.item.title.localizedCaseInsensitiveContains(needle) }) {
            Task { [ui] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.5))
                    ui.selection = ui.selection == task.id ? nil : task.id
                }
            }
        }
        switch LaunchOptions.sheet {
        case "edit": ui.editing = ui.selection
        case "create": ui.creating = .init(source: nil)
        default: break
        }
    }

    /// For screenshots of the sync states: one saving, one failed, one conflict, one needing a choice.
    private func seedSampleStates() async {
        await store.refresh()
        let tasks = store.tasks
        func find(_ text: String) -> TaskID? { tasks.first { $0.item.title.contains(text) }?.id }
        if let id = find("Offboard"), let jira = store.connector(for: .jira) as? SampleConnector {
            jira.failures["Offboard contractor laptops"] = .forbidden("Jira says you can't do that: You don't have permission to transition this issue.")
            store.setCompleted(id, true)
        }
        if let id = find("Renew passport"), let reminders = store.connector(for: .reminders) as? SampleConnector {
            store.edit(id, title: "Renew passport and visa")
            reminders.externalEdit(id) { $0.title = "Renew passport (book appointment)" }
            reminders.failures["Renew passport"] = .offline
        }
        if let id = find("runbook") { store.setCompleted(id, true) }
        if let id = find("conference room"), let slack = store.connector(for: .slack) as? SampleConnector {
            slack.externalEdit(id) { $0.title = "Follow up on the conference room booking issue with facilities" }
        }
        try? await Task.sleep(for: .seconds(1))
    }
}
