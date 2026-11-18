import Foundation
import Observation
import SwiftUI

/// A task as the list shows it: the source's copy with any unsaved change on top.
nonisolated struct DisplayTask: Identifiable, Hashable, Sendable {
    var item: TaskItem
    /// What the source last confirmed.
    var base: TaskItem
    var write: PendingWrite?
    /// The source changed it since the previous sync, not through Rover.
    var changedElsewhere: Bool

    var id: TaskID { item.id }

    /// Completed according to the source (not just asked for in Rover).
    var isConfirmedDone: Bool { base.isCompleted && write?.change.completed == nil }
}

/// The single place tasks live in the app. Sources stay authoritative: the
/// store shows what they last sent, layers the user's unsaved changes on top,
/// and only drops a change once the source confirms it (or the user discards it).
@MainActor
@Observable
final class TaskStore {
    private(set) var connectors: [SourceKind: any SourceConnector] = [:]
    private(set) var items: [TaskID: TaskItem] = [:]
    private(set) var pending: [TaskID: PendingWrite] = [:]
    private(set) var status: [SourceKind: SourceStatus] = [:]
    /// Items the source changed since the previous sync, until the user looks at them.
    private(set) var changedElsewhere: Set<TaskID> = []
    /// Items just completed in Rover: they stay for a moment to slide out of the list.
    /// When each one was completed, so its row can slide by the clock.
    private(set) var slidingSince: [TaskID: Date] = [:]
    var slidingAway: Set<TaskID> { Set(slidingSince.keys) }
    /// From the system's network monitor only: a source timing out doesn't make Rover "offline".
    var isOnline = true {
        didSet { if isOnline && !oldValue { Task { await retryWaiting() } } }
    }

    private let persistence: Persistence?
    private var inFlight: Set<TaskID> = []
    /// Sources asked to refresh while they already were: they fetch once more when that one ends,
    /// so a change announced mid-fetch (Slack's live connection) isn't missed.
    private var refreshAgain: Set<SourceKind> = []

    init(connectors: [any SourceConnector], persistence: Persistence?) {
        var byKind: [SourceKind: any SourceConnector] = [:]
        for connector in connectors { byKind[connector.kind] = connector }
        self.connectors = byKind
        self.persistence = persistence
        if let snapshot = persistence?.load() {
            for item in snapshot.items where byKind[item.source]?.connection.isConnected == true {
                items[item.id] = item
            }
            for var write in snapshot.pending {
                // A save cut short by quitting: send it again (it's checked against the source first).
                if case .saving = write.state { write.state = .waiting("Not saved yet.") }
                pending[write.id] = write
            }
            status = snapshot.status
        }
    }

    func connector(for kind: SourceKind) -> (any SourceConnector)? { connectors[kind] }

    /// Where Open Message goes: straight into the Slack app when it's installed, else the web link.
    func messageURL(for item: TaskItem) -> URL? {
        guard let url = item.messageURL else { return nil }
        return (connectors[.slack] as? SlackConnector)?.appURL(forMessage: url) ?? url
    }

    var connectedSources: [SourceKind] {
        SourceKind.allCases.filter { connectors[$0]?.connection.isConnected == true }
    }

    // MARK: - What the list shows

    var tasks: [DisplayTask] {
        var result: [TaskID: DisplayTask] = [:]
        for (id, item) in items {
            result[id] = DisplayTask(item: item, base: item, write: nil, changedElsewhere: changedElsewhere.contains(id))
        }
        // Unsaved changes show even when the item has since left the source's results.
        for (id, write) in pending {
            let base = items[id] ?? write.base
            result[id] = DisplayTask(item: write.change.applied(to: base), base: base, write: write,
                                     changedElsewhere: changedElsewhere.contains(id))
        }
        return Array(result.values)
    }

    func task(_ id: TaskID) -> DisplayTask? {
        tasks.first { $0.id == id }
    }

    var lastSync: Date? {
        connectedSources.compactMap { status[$0]?.lastSync }.min()
    }

    var isSyncing: Bool { status.values.contains { $0.isSyncing } }

    // MARK: - Refresh

    /// Fetches every connected source (or the ones given) and merges what comes back.
    func refresh(_ sources: [SourceKind]? = nil) async {
        let kinds = (sources ?? SourceKind.allCases).filter { connectors[$0]?.connection.isConnected == true }
        await withTaskGroup(of: Void.self) { group in
            for kind in kinds {
                group.addTask { await self.refreshOne(kind) }
            }
        }
        await retryWaiting()
    }

    private func refreshOne(_ kind: SourceKind) async {
        guard let connector = connectors[kind] else { return }
        guard !(status[kind]?.isSyncing ?? false) else {
            refreshAgain.insert(kind)
            return
        }
        status[kind, default: SourceStatus()].isSyncing = true
        await fetchOne(kind, from: connector)
        while refreshAgain.remove(kind) != nil {
            await fetchOne(kind, from: connector)
        }
        status[kind]?.isSyncing = false
    }

    private func fetchOne(_ kind: SourceKind, from connector: any SourceConnector) async {
        do {
            let fetched = try await connector.fetchAll()
            merge(fetched, from: kind)
            // Saved like any change you make, so a refusal shows up with Retry.
            for (id, change) in await connector.automaticChanges() where pending[id] == nil && items[id] != nil {
                perform(change, on: id)
            }
            status[kind]?.lastSync = .now
            status[kind]?.lastError = connector.warning
            status[kind]?.authProblem = nil
        } catch {
            let error = SourceError.from(error, source: kind)
            status[kind]?.lastError = error.localizedDescription
            if error.isAuthProblem { status[kind]?.authProblem = error.localizedDescription }
        }
        save()
    }

    /// Replaces a source's items with a fresh fetch. Stable IDs mean a repeat
    /// fetch updates rows rather than adding new ones.
    func merge(_ fetched: [TaskItem], from kind: SourceKind) {
        var fresh: [TaskID: TaskItem] = [:]
        for item in fetched where item.source == kind { fresh[item.id] = item }

        for (id, item) in fresh {
            if let previous = items[id], previous.sourceUpdatedAt != item.sourceUpdatedAt, previous != item {
                changedElsewhere.insert(id)
            }
            // An unsaved change whose fields were also changed in the source becomes a conflict.
            if var write = pending[id], !inFlight.contains(id) {
                switch write.state {
                case .waiting, .failed:
                    let remaining = write.change.removingNoOps(against: item)
                    let fields = remaining.conflictingFields(base: write.base, remote: item)
                    if remaining.isEmpty {
                        pending[id] = nil
                    } else if !fields.isEmpty {
                        write.state = .conflict(remote: item, fields: fields)
                        pending[id] = write
                    }
                default: break
                }
            }
        }
        for id in items.keys where id.source == kind { items[id] = nil }
        items.merge(fresh) { _, new in new }
        changedElsewhere = changedElsewhere.filter { $0.source != kind || fresh[$0] != nil }
    }

    func markSeen(_ id: TaskID) {
        if changedElsewhere.contains(id) { changedElsewhere.remove(id) }
    }

    // MARK: - Changes

    /// Completions waiting to hear from the source how they can finish (Jira), each with
    /// a token so undoing during the check makes its answer moot.
    private var completionChecks: [TaskID: UUID] = [:]
    var checkingCompletion: Set<TaskID> { Set(completionChecks.keys) }
    /// Why some ways to finish aren't offered, shown with the choices (not saved: it's asked again next time).
    private(set) var completionNotes: [TaskID: [String]] = [:]

    func setCompleted(_ id: TaskID, _ completed: Bool, choice: CompletionChoice? = nil) {
        if !completed, completionChecks.removeValue(forKey: id) != nil { return }   // undone before anything was sent
        guard completed, choice == nil, let task = task(id), task.write == nil, let connector = connectors[id.source] else {
            finishCompleting(id, completed, choice: choice)
            return
        }
        // Ask first how it can be finished. More than one way (Done, Won't Do…) means
        // asking you before anything is sent, and before the row slides away.
        guard completionChecks[id] == nil else { return }
        let token = UUID()
        completionChecks[id] = token
        Task {
            let options = try? await connector.completionChoices(for: task.base)
            guard completionChecks[id] == token else { return }
            completionChecks[id] = nil
            // Ask when there's more than one way, or when the one way isn't the usual one
            // because the others need fields Rover can't fill (so it never cancels by surprise).
            if let options, options.choices.count > 1 || (options.choices.count == 1 && !options.unavailable.isEmpty) {
                pending[id] = PendingWrite(id: id, base: task.base, change: TaskChange(completed: true), state: .needsChoice(options.choices))
                completionNotes[id] = options.unavailable.isEmpty ? nil : options.unavailable
                save()
            } else {
                // One way (or the source can't say now): go ahead; a problem comes back with its message.
                finishCompleting(id, true, choice: options?.choices.first)
            }
        }
    }

    private func finishCompleting(_ id: TaskID, _ completed: Bool, choice: CompletionChoice?) {
        perform(TaskChange(completed: completed, completionChoice: choice), on: id)
        if completed { slideAway(id) } else { slidingSince[id] = nil }
    }

    /// The row shows its checkmark, slides out (TaskListView), then the list closes up.
    private func slideAway(_ id: TaskID) {
        slidingSince[id] = .now
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.slideMilliseconds))
            withAnimation(.easeOut(duration: 0.2)) { self?.slidingSince[id] = nil }
        }
    }

    // MARK: - Comments

    /// Kept while Rover runs, so an expanded task shows them at once and then updates.
    private(set) var comments: [TaskID: CommentThread] = [:]
    private(set) var commentErrors: [TaskID: String] = [:]

    func loadComments(_ id: TaskID) async {
        guard let item = items[id], let connector = connectors[id.source] else { return }
        do {
            let thread = try await connector.comments(for: item)
            // Grows into place rather than jumping when an open task's comments arrive.
            withAnimation(.snappy(duration: 0.25)) {
                comments[id] = thread
                commentErrors[id] = nil
            }
        } catch {
            // Closing the task cancels the load; that isn't a failure worth showing.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            commentErrors[id] = SourceError.from(error, source: id.source).localizedDescription
        }
    }

    /// Posts straight to the source (no offline queue): a comment others read shouldn't go out late without you seeing it.
    func addComment(_ text: String, internal isInternal: Bool, to id: TaskID) async throws {
        guard let item = items[id], let connector = connectors[id.source] else { throw SourceError.notConnected(id.source) }
        do {
            try await connector.addComment(text, internal: isInternal, to: item)
        } catch {
            throw SourceError.from(error, source: id.source)
        }
        await loadComments(id)
    }

    /// How long a completed row stays to play its slide-away animation.
    static let slideMilliseconds = 480

    func edit(_ id: TaskID, title: String? = nil, due: TaskChange.DueChange? = nil) {
        perform(TaskChange(title: title, due: due), on: id)
    }

    /// Records the change (so it survives anything) and sends it to the source.
    func perform(_ change: TaskChange, on id: TaskID) {
        guard let base = pending[id]?.base ?? items[id] else { return }
        var merged = (pending[id]?.change ?? TaskChange()).merged(with: change)
        changedElsewhere.remove(id)
        // While a save is in flight, keep the values the user wants even if they
        // match the old copy: the save may land, and then they need sending back.
        let sending = inFlight.contains(id)
        if !sending { merged = merged.removingNoOps(against: base) }
        if merged.isEmpty {
            // The user put it back the way the source has it.
            pending[id] = nil
            save()
            return
        }
        pending[id] = PendingWrite(id: id, base: base, change: merged, state: .saving)
        save()
        if !sending { Task { await send(id) } }
    }

    func retry(_ id: TaskID) {
        guard pending[id] != nil else { return }
        pending[id]?.state = .saving
        Task { await send(id) }
    }

    func discard(_ id: TaskID) {
        guard !inFlight.contains(id) else { return }
        pending[id] = nil
        slidingSince[id] = nil
        completionNotes[id] = nil
        save()
    }

    /// Conflict: write the user's version over the source's.
    func keepMine(_ id: TaskID) {
        guard var write = pending[id], case .conflict(let remote, _) = write.state else { return }
        write.base = remote
        write.state = .saving
        pending[id] = write
        items[id] = remote
        Task { await send(id) }
    }

    /// Conflict: drop the user's change and show the source's version.
    func useTheirs(_ id: TaskID) {
        guard let write = pending[id], case .conflict(let remote, _) = write.state else { return }
        pending[id] = nil
        items[id] = remote
        save()
    }

    func choose(_ choice: CompletionChoice, for id: TaskID) {
        guard var write = pending[id] else { return }
        write.change.completionChoice = choice
        write.state = .saving
        pending[id] = write
        completionNotes[id] = nil
        // Chosen: now it can leave the list.
        if write.change.completed == true { slideAway(id) }
        Task { await send(id) }
    }

    private func retryWaiting() async {
        for (id, write) in pending {
            if case .waiting = write.state, connectors[id.source]?.connection.isUsable == true {
                pending[id]?.state = .saving
                await send(id)
            }
        }
    }

    /// Checks the source's current copy, then writes. Success is only recorded
    /// with the item the source sends back.
    func send(_ id: TaskID) async {
        guard !inFlight.contains(id), let write = pending[id], let connector = connectors[id.source] else { return }
        guard connector.connection.isConnected else {
            setState(.failed("\(id.source.fullName) isn't connected. Reconnect it in Settings, or discard this change."), for: id)
            return
        }
        inFlight.insert(id)
        var remoteSeen: TaskItem?
        do {
            defer { inFlight.remove(id) }
            guard let remote = try await connector.fetch(id) else {
                setState(.failed("This item no longer exists in \(id.source.name), or you no longer have access to it."), for: id)
                return
            }
            remoteSeen = remote
            let change = write.change.removingNoOps(against: remote)
            let conflicts = change.conflictingFields(base: write.base, remote: remote)
            if !conflicts.isEmpty {
                setState(.conflict(remote: remote, fields: conflicts), for: id)
                return
            }
            let confirmed = change.isEmpty ? remote : try await connector.apply(change, to: remote)
            items[id] = confirmed
            status[id.source]?.authProblem = nil
            // The user may have changed it again while this was saving.
            if let latest = pending[id], latest.change != write.change {
                let remaining = latest.change.removingNoOps(against: confirmed)
                pending[id] = remaining.isEmpty ? nil
                    : PendingWrite(id: id, base: confirmed, change: remaining, state: .saving)
                save()
                if !remaining.isEmpty {
                    inFlight.remove(id)
                    await send(id)
                }
                return
            }
            pending[id] = nil
            save()
        } catch SourceError.needsChoice(let choices) {
            if droppedWhileSending(id, sent: write, reference: remoteSeen ?? write.base) { return }
            setState(.needsChoice(choices), for: id)
        } catch {
            if droppedWhileSending(id, sent: write, reference: remoteSeen ?? write.base) { return }
            let error = SourceError.from(error, source: id.source)
            if error.isAuthProblem { status[id.source, default: SourceStatus()].authProblem = error.localizedDescription }
            setState(error.isTransient ? .waiting(error.localizedDescription) : .failed(error.localizedDescription), for: id)
        }
    }

    /// A save failed, but meanwhile the user undid their change: nothing is left to save.
    private func droppedWhileSending(_ id: TaskID, sent: PendingWrite, reference: TaskItem) -> Bool {
        guard let latest = pending[id], latest.change != sent.change,
              latest.change.removingNoOps(against: reference).isEmpty else { return false }
        pending[id] = nil
        slidingSince[id] = nil
        save()
        return true
    }

    private func setState(_ state: PendingWrite.State, for id: TaskID) {
        guard pending[id] != nil else { return }
        pending[id]?.state = state
        pending[id]?.updatedAt = .now
        if case .saving = state {} else { slidingSince[id] = nil }
        save()
    }

    // MARK: - Create

    /// Creates the task in its source. Throws (and creates nothing locally) when the source says no.
    @discardableResult
    func create(_ task: NewTask) async throws -> TaskItem {
        guard let connector = connectors[task.target.source] else { throw SourceError.notConnected(task.target.source) }
        do {
            let item = try await connector.create(task)
            items[item.id] = item
            save()
            return item
        } catch {
            throw SourceError.from(error, source: task.target.source)
        }
    }

    // MARK: - Connections

    /// Unsaved changes that disconnecting `kind` would throw away.
    func pendingCount(for kind: SourceKind) -> Int {
        pending.keys.filter { $0.source == kind }.count
    }

    /// Forgets the source's credentials, its cached items and its unsaved changes.
    func disconnect(_ kind: SourceKind) {
        connectors[kind]?.disconnect()
        for id in items.keys where id.source == kind { items[id] = nil }
        for id in pending.keys where id.source == kind { pending[id] = nil }
        changedElsewhere = changedElsewhere.filter { $0.source != kind }
        status[kind] = nil
        save()
    }

    /// After the user connects or reconnects a source in Settings.
    func didConnect(_ kind: SourceKind) {
        status[kind, default: SourceStatus()].authProblem = nil
        status[kind]?.lastError = nil
        Task { await refresh([kind]) }
    }

    private func save() {
        persistence?.save(Snapshot(items: Array(items.values), pending: Array(pending.values), status: status))
    }

    func flush() {
        persistence?.writeNow(Snapshot(items: Array(items.values), pending: Array(pending.values), status: status))
    }
}
