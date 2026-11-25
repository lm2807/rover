import Foundation
import Testing
@testable import Rover

@MainActor
@Suite("Sync engine")
struct TaskStoreTests {
    let source: SampleConnector
    let store: TaskStore
    let id = TaskID(source: .jira, itemID: "1")

    init() async {
        source = SampleConnector(kind: .jira, items: [
            TaskItem(id: TaskID(source: .jira, itemID: "1"), title: "Rotate certificates", due: Due(day: CalendarDay(year: 2026, month: 11, day: 10)),
                     reference: "PLAT-1", sourceUpdatedAt: Date(timeIntervalSince1970: 1000)),
            TaskItem(id: TaskID(source: .jira, itemID: "2"), title: "Order keys", sourceUpdatedAt: Date(timeIntervalSince1970: 1000)),
        ])
        store = TaskStore(connectors: [source], persistence: nil)
        await store.refresh()
    }

    /// Lets the store's background sends finish.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
    }

    @Test func refetchingDoesNotDuplicateRows() async {
        await store.refresh()
        await store.refresh()
        #expect(store.tasks.count == 2)
        #expect(Set(store.tasks.map(\.id)).count == 2)
    }

    @Test func automaticChangesAreSavedAfterARefresh() async {
        let me = Person(id: "U1", name: "Me")
        let other = TaskID(source: .jira, itemID: "2")
        source.failures["Rotate certificates"] = .forbidden("No permission.")
        store.edit(id, title: "Mine, unsaved")   // a change that didn't save: left alone
        await settle()
        source.failures = [:]
        source.automatic = [other: TaskChange(assignee: .set(me)), id: TaskChange(assignee: .set(me))]
        await store.refresh()
        await settle()
        #expect(source.items[other]?.assignees == [me])
        #expect(source.items[id]?.assignees == nil)
    }

    @Test func successfulWriteIsRecordedOnlyFromTheSourcesReply() async {
        store.edit(id, title: "Rotate staging certificates")
        #expect(store.pending[id] != nil)
        #expect(store.task(id)?.item.title == "Rotate staging certificates")
        await settle()
        #expect(store.pending[id] == nil)
        #expect(store.items[id]?.title == "Rotate staging certificates")
        #expect(source.items[id]?.title == "Rotate staging certificates")
    }

    @Test func failedWriteIsKeptWithItsMessage() async {
        source.failures["Rotate certificates"] = .forbidden("No permission.")
        store.setCompleted(id, true)
        await settle()
        guard case .failed(let message) = store.pending[id]?.state else {
            Issue.record("expected failed, got \(String(describing: store.pending[id]?.state))")
            return
        }
        #expect(message == "No permission.")
        #expect(store.items[id]?.isCompleted == false, "the source's copy is untouched")
        #expect(store.task(id)?.item.isCompleted == true, "the user's intent is still shown")
        #expect(store.task(id)?.isConfirmedDone == false)

        source.failures = [:]
        store.retry(id)
        await settle()
        #expect(store.pending[id] == nil)
        #expect(store.items[id]?.isCompleted == true)
    }

    @Test func offlineWritesWait() async {
        source.failures["Rotate certificates"] = .offline
        store.edit(id, title: "New")
        await settle()
        guard case .waiting = store.pending[id]?.state else {
            Issue.record("expected waiting")
            return
        }
        source.failures = [:]
        await store.refresh()
        await settle()
        #expect(store.pending[id] == nil)
        #expect(source.items[id]?.title == "New")
    }

    @Test func sameFieldChangedInSourceIsAConflict() async {
        source.failures["Rotate certificates"] = .offline
        store.edit(id, title: "Mine")
        await settle()
        source.failures = [:]
        source.externalEdit(id) { $0.title = "Theirs" }
        store.retry(id)
        await settle()
        guard case .conflict(let remote, let fields) = store.pending[id]?.state else {
            Issue.record("expected conflict, got \(String(describing: store.pending[id]?.state))")
            return
        }
        #expect(remote.title == "Theirs")
        #expect(fields == ["title"])
        #expect(source.items[id]?.title == "Theirs", "nothing was overwritten")
    }

    @Test func keepMineWritesOverTheSource() async {
        source.failures["Rotate certificates"] = .offline
        store.edit(id, title: "Mine")
        await settle()
        source.failures = [:]
        source.externalEdit(id) { $0.title = "Theirs" }
        store.retry(id)
        await settle()
        store.keepMine(id)
        await settle()
        #expect(store.pending[id] == nil)
        #expect(source.items[id]?.title == "Mine")
    }

    @Test func useTheirsDropsTheLocalChange() async {
        source.failures["Rotate certificates"] = .offline
        store.edit(id, title: "Mine")
        await settle()
        source.failures = [:]
        source.externalEdit(id) { $0.title = "Theirs" }
        store.retry(id)
        await settle()
        store.useTheirs(id)
        #expect(store.pending[id] == nil)
        #expect(store.task(id)?.item.title == "Theirs")
    }

    @Test func differentFieldChangedInSourceIsNotAConflict() async {
        source.externalEdit(id) { $0.due = nil }
        store.edit(id, title: "Mine")
        await settle()
        #expect(store.pending[id] == nil)
        #expect(source.items[id]?.title == "Mine")
        #expect(source.items[id]?.due == nil, "the source's other change is kept")
    }

    @Test func undoingBeforeSaveLeavesNothingPending() async {
        store.setCompleted(id, true)
        store.setCompleted(id, false)
        await settle()
        #expect(store.pending[id] == nil)
        #expect(source.items[id]?.isCompleted == false)
    }

    @Test func undoingWhileAFailingSaveIsInFlightDropsIt() async throws {
        source.delay = .milliseconds(150)
        source.failures["Rotate certificates"] = .offline
        store.setCompleted(id, true)
        try await Task.sleep(for: .milliseconds(200))   // past the "how can it finish?" check, into the save
        store.setCompleted(id, false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.pending[id] == nil)
    }

    @Test func undoingWhileASaveLandsSendsItBack() async throws {
        source.delay = .milliseconds(150)
        store.setCompleted(id, true)
        try await Task.sleep(for: .milliseconds(200))   // past the check, into the save
        store.setCompleted(id, false)
        try await Task.sleep(for: .milliseconds(500))
        #expect(store.pending[id] == nil)
        #expect(source.items[id]?.isCompleted == false, "the completion that landed was reversed")
        #expect(source.writes.count == 2)
    }

    @Test func undoingDuringTheCheckSendsNothing() async throws {
        source.delay = .milliseconds(150)
        store.setCompleted(id, true)
        #expect(store.checkingCompletion.contains(id))
        store.setCompleted(id, false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.pending[id] == nil)
        #expect(source.writes.isEmpty)
        #expect(store.slidingAway.isEmpty)
    }

    @Test func severalWaysToFinishAskBeforeSlidingAway() async {
        source.choices["Rotate certificates"] = [CompletionChoice(id: "31", label: "Done", detail: "1"),
                                                 CompletionChoice(id: "31", label: "Won't Do", detail: "2")]
        store.setCompleted(id, true)
        await settle()
        guard case .needsChoice(let choices) = store.pending[id]?.state else {
            Issue.record("expected a choice, got \(String(describing: store.pending[id]?.state))")
            return
        }
        #expect(store.slidingAway.isEmpty, "stays in the list until you choose")
        #expect(source.writes.isEmpty, "nothing sent before choosing")
        store.choose(choices[1], for: id)
        #expect(store.slidingAway.contains(id))
        await settle()
        #expect(source.items[id]?.isCompleted == true)
        #expect(store.pending[id] == nil)
    }

    @Test func aLoneUnusualFinishIsAskedNotDone() async {
        // The only usable way is "Cancel"; "Done" needs a field Rover can't fill. Rover must ask, not cancel.
        source.choices["Rotate certificates"] = [CompletionChoice(id: "51", label: "Mark as canceled → Canceled")]
        source.unavailable["Rotate certificates"] = ["Done (needs Root cause)"]
        store.setCompleted(id, true)
        await settle()
        guard case .needsChoice = store.pending[id]?.state else {
            Issue.record("expected to be asked, got \(String(describing: store.pending[id]?.state))")
            return
        }
        #expect(source.writes.isEmpty)
        #expect(store.completionNotes[id] == ["Done (needs Root cause)"])
        store.discard(id)
        #expect(store.completionNotes[id] == nil)
    }

    @Test func multipleWaysToCompleteAskTheUser() async {
        let choices = [CompletionChoice(id: "31", label: "Done · Done", detail: "1"),
                       CompletionChoice(id: "31", label: "Done · Won't Do", detail: "2")]
        source.choices["Rotate certificates"] = choices
        store.setCompleted(id, true)
        await settle()
        guard case .needsChoice(let offered) = store.pending[id]?.state else {
            Issue.record("expected needsChoice")
            return
        }
        #expect(offered == choices)
        store.choose(choices[1], for: id)
        await settle()
        #expect(store.pending[id] == nil)
        #expect(source.writes.last?.completionChoice == choices[1])
    }

    @Test func externalChangesAreFlagged() async {
        source.externalEdit(TaskID(source: .jira, itemID: "2")) { $0.title = "Order more keys" }
        await store.refresh()
        #expect(store.changedElsewhere.contains(TaskID(source: .jira, itemID: "2")))
        #expect(!store.changedElsewhere.contains(id))
    }

    @Test func disconnectingForgetsCachedItemsAndChanges() async {
        source.failures["Rotate certificates"] = .forbidden("No.")
        store.edit(id, title: "x")
        await settle()
        #expect(store.pendingCount(for: .jira) == 1)
        store.disconnect(.jira)
        #expect(store.tasks.isEmpty)
        #expect(store.pending.isEmpty)
    }

    @Test func pendingChangesSurviveARestart() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "rover-test-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let persistence = Persistence(url: url)
        let first = TaskStore(connectors: [source], persistence: persistence)
        await first.refresh()
        source.failures["Rotate certificates"] = .forbidden("No.")
        first.edit(id, title: "Kept")
        await settle()
        first.flush()

        let second = TaskStore(connectors: [source], persistence: Persistence(url: url))
        #expect(second.pending[id]?.change.title == "Kept")
        #expect(second.task(id)?.item.title == "Kept")
    }
}

@Suite("Views and grouping")
struct TaskQueryTests {
    let today = CalendarDay(year: 2026, month: 11, day: 5)

    func task(_ title: String, due: Int?, done: Bool = false) -> DisplayTask {
        let item = TaskItem(id: TaskID(source: .reminders, itemID: title), title: title, isCompleted: done,
                            due: due.map { Due(day: CalendarDay(year: 2026, month: 11, day: 5).adding(days: $0)) })
        return DisplayTask(item: item, base: item, write: nil, changedElsewhere: false)
    }

    @Test func allGroupsByDue() {
        let tasks = [task("late", due: -2), task("now", due: 0), task("soon", due: 3), task("someday", due: nil), task("done", due: 0, done: true)]
        let sections = TaskQuery(view: .all).sections(tasks, slidingAway: [], today: today)
        #expect(sections.map(\.id) == ["overdue", "today", "later", "undated"])
        #expect(sections.flatMap(\.tasks).count == 4)
    }

    @Test func aTimePassedTodayIsOverdue() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: today.date())!
        let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: today.date())!
        func timed(_ title: String, _ time: Date) -> DisplayTask {
            let item = TaskItem(id: TaskID(source: .reminders, itemID: title), title: title, due: Due(day: today, time: time))
            return DisplayTask(item: item, base: item, write: nil, changedElsewhere: false)
        }
        let sections = TaskQuery(view: .all).sections([timed("missed", morning), timed("tonight", evening), task("date only", due: 0)],
                                                      slidingAway: [], today: today, now: morning.addingTimeInterval(3600))
        #expect(sections.map(\.id) == ["overdue", "today"])
        #expect(sections[0].tasks.map(\.item.title) == ["missed"])
        #expect(Set(sections[1].tasks.map(\.item.title)) == ["tonight", "date only"])
    }

    @Test func todayIncludesOverdueOnly() {
        let tasks = [task("late", due: -2), task("now", due: 0), task("soon", due: 3), task("someday", due: nil)]
        let titles = TaskQuery(view: .today).sections(tasks, slidingAway: [], today: today).flatMap(\.tasks).map(\.item.title)
        #expect(titles == ["late", "now"])
    }

    @Test func upcomingIsByDay() {
        let tasks = [task("a", due: 1), task("b", due: 1), task("c", due: 9), task("d", due: 0)]
        let sections = TaskQuery(view: .upcoming).sections(tasks, slidingAway: [], today: today)
        #expect(sections.map(\.title).first == "Tomorrow")
        #expect(sections.map { $0.tasks.count } == [2, 1])
    }

    @Test func justCompletedStaysOnlyToSlideAway() {
        let done = task("done", due: 0, done: true)
        #expect(TaskQuery(view: .all).sections([done], slidingAway: [done.id], today: today).flatMap(\.tasks).count == 1)
        #expect(TaskQuery(view: .all).sections([done], slidingAway: [], today: today).isEmpty)
    }

    @Test func completionThatDidntSaveComesBack() {
        var saving = task("saving", due: 0, done: true)
        saving.write = PendingWrite(id: saving.id, base: saving.base, change: TaskChange(completed: true), state: .saving)
        #expect(!TaskQuery.isOpen(saving, slidingAway: []))
        var failed = saving
        failed.write?.state = .failed("No permission.")
        #expect(TaskQuery.isOpen(failed, slidingAway: []))
    }

    @Test func searchAndSourceFilter() {
        let tasks = [task("Renew passport", due: nil), task("Call dentist", due: nil)]
        #expect(TaskQuery(view: .all, search: "pass").count(tasks, slidingAway: [], today: today) == 1)
        #expect(TaskQuery(view: .all, source: .jira).count(tasks, slidingAway: [], today: today) == 0)
    }

    @Test func calendarDayParsing() {
        #expect(CalendarDay(iso: "2026-11-10")?.iso == "2026-11-10")
        #expect(CalendarDay(iso: "2026-11-10T09:00:00.000+0000") == CalendarDay(year: 2026, month: 11, day: 10))
        #expect(CalendarDay(iso: "not a date") == nil)
        #expect(CalendarDay(year: 2026, month: 12, day: 31).adding(days: 1) == CalendarDay(year: 2027, month: 1, day: 1))
    }
}

@MainActor
@Suite("Text size")
struct TextSizeTests {
    /// View › Bigger Text used to recurse forever (a didSet assigning its own property).
    @Test func stepsAndClampsWithoutRecursing() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "textSize")
        defer { if let saved { defaults.set(saved, forKey: "textSize") } else { defaults.removeObject(forKey: "textSize") } }

        let ui = UIState()
        ui.textSizeIndex = 0
        for _ in 0..<(TextScale.steps.count + 2) { ui.textSizeIndex += 1 }
        #expect(ui.textSizeIndex == TextScale.steps.count - 1)
        for _ in 0..<(TextScale.steps.count + 2) { ui.textSizeIndex -= 1 }
        #expect(ui.textSizeIndex == 0)
        #expect(defaults.integer(forKey: "textSize") == 0)
    }
}

@Suite("Due date shortcuts")
struct DueShortcutTests {
    let calendar = Calendar(identifier: .gregorian)

    func options(_ day: Int) -> [String] {
        // November 2026: the 2nd is a Monday … the 8th a Sunday.
        DueShortcut.options(today: CalendarDay(year: 2026, month: 11, day: day), calendar: calendar)
            .map { "\($0.title) \($0.day.day)" }
    }

    @Test func choicesThroughTheWeek() {
        #expect(options(2) == ["Today 2", "Tomorrow 3", "This Weekend 7", "Next Week 9"])   // Monday
        #expect(options(5) == ["Today 5", "Tomorrow 6", "This Weekend 7", "Next Week 9"])   // Thursday
        #expect(options(6) == ["Today 6", "Tomorrow 7", "Next Week 9"])                     // Friday: Saturday is tomorrow
        #expect(options(7) == ["Today 7", "Tomorrow 8", "Next Week 9"])                     // Saturday
        #expect(options(8) == ["Today 8", "Tomorrow 9"])                                    // Sunday: Monday is tomorrow
    }

    @Test func laterTodayLandsOnTheMinute() {
        let minute: TimeInterval = 999_999_960   // on a minute
        let now = Date(timeIntervalSinceReferenceDate: minute + 42)
        #expect(DueShortcut.in(hours: 1, from: now) == Date(timeIntervalSinceReferenceDate: minute + 3600 + 60))
        #expect(DueShortcut.in(hours: 3, from: now).timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) == 0)
    }

    @Test func timeMenuRunsEveryHalfHourFromSevenToTen() {
        let day = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 16, minute: 32))!
        let times = DueShortcut.halfHours(on: day, calendar: calendar).map { calendar.dateComponents([.hour, .minute], from: $0) }
        #expect(times.count == 31)
        #expect(times.first == DateComponents(hour: 7, minute: 0) && times[1] == DateComponents(hour: 7, minute: 30))
        #expect(times.last == DateComponents(hour: 22, minute: 0))
    }
}

@Suite("Window after sleep")
struct WindowRestoreTests {
    private let right = NSRect(x: 2560, y: 0, width: 1280, height: 1415)
    private let screen = NSRect(x: 2560, y: 0, width: 2560, height: 1415)

    @Test func putsBackTheChosenFrameOnceItFits() {
        let squeezed = NSRect(x: 2560, y: 80, width: 1280, height: 1335)
        #expect(WindowController.restoredFrame(chosen: right, current: squeezed, screens: [screen]) == right)
    }

    @Test func waitsWhileTheScreenIsMissingOrHasTheDock() {
        let squeezed = NSRect(x: 2560, y: 80, width: 1280, height: 1335)
        let withDock = NSRect(x: 2560, y: 80, width: 2560, height: 1335)
        #expect(WindowController.restoredFrame(chosen: right, current: squeezed, screens: [withDock]) == nil)
        #expect(WindowController.restoredFrame(chosen: right, current: squeezed, screens: []) == nil)
        #expect(WindowController.restoredFrame(chosen: right, current: right, screens: [screen]) == nil)
    }
}
