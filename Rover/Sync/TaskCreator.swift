import Foundation

/// Creating a task without the New Task sheet: from Tinycast, Siri and the share sheet. It takes
/// the same steps as the sheet (the remembered or "Task" issue type, and no create when the
/// source needs fields Rover can't fill), so a task made any way is made the same way.
@MainActor
struct TaskCreator {
    let connectors: [SourceKind: any SourceConnector]
    /// Saves the task: through the store in the app (so it shows right away), straight to the source elsewhere.
    var save: (NewTask) async throws -> TaskItem

    init(connectors: [any SourceConnector], save: ((NewTask) async throws -> TaskItem)? = nil) {
        let byKind = Dictionary(connectors.map { ($0.kind, $0) }) { first, _ in first }
        self.connectors = byKind
        self.save = save ?? { task in
            guard let connector = byKind[task.target.source] else { throw SourceError.notConnected(task.target.source) }
            return try await connector.create(task)
        }
    }

    struct Failure: LocalizedError {
        enum Kind { case badRequest, refused, transient }
        var kind: Kind
        var message: String
        var errorDescription: String? { message }

        static func from(_ error: Error, source: SourceKind, creating: Bool) -> Failure {
            if let failure = error as? Failure { return failure }
            let problem = SourceError.from(error, source: source)
            let lead = creating ? "\(source.name) didn't create it. " : ""
            return Failure(kind: problem.isTransient ? .transient : .refused, message: lead + problem.localizedDescription)
        }
    }

    struct Prepared {
        var kind: SourceKind
        var target: CreateTarget
        var kindID: String?
        var form: CreateForm
    }

    func connector(for kind: SourceKind) throws -> any SourceConnector {
        guard let connector = connectors[kind], connector.connection.isUsable else {
            throw Failure(kind: .refused, message: "\(kind.fullName) isn't connected in Rover.")
        }
        return connector
    }

    /// The target, its issue type and form. With no target ID, the quick-add default (see `CreateDefaults`).
    func prepare(source kind: SourceKind, targetID: String?) async throws -> Prepared {
        let connector = try connector(for: kind)
        do {
            let targets = try await connector.createTargets()
            let found = targetID.map { id in targets.first { $0.id == id } } ?? CreateDefaults.quickTarget(in: targets, source: kind)
            guard let target = found else {
                throw Failure(kind: .refused, message: targetID == nil
                              ? "There's nowhere Rover can create a task in \(kind.fullName)."
                              : "Rover can't create in that \(kind.containerNoun) anymore.")
            }
            let kinds = try await connector.createKinds(for: target)
            let kindID = CreateDefaults.kindID(in: kinds, for: target)
            let form = try await connector.createForm(for: target, kindID: kindID)
            guard form.blockers.isEmpty else { throw Failure(kind: .refused, message: form.blockers.joined(separator: " ")) }
            return Prepared(kind: kind, target: target, kindID: kindID, form: form)
        } catch {
            throw Failure.from(error, source: kind, creating: false)
        }
    }

    /// Creates the task once the source confirms it. `choices` are option IDs by field; a link
    /// is kept with the task where the source has a place for it.
    func create(title rawTitle: String, source: SourceKind, targetID: String?, choices: [String: String] = [:],
                due: Due? = nil, notes: String? = nil, link: URL? = nil) async throws -> (TaskItem, Prepared) {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Failure(kind: .badRequest, message: "Type a title first.") }
        let prepared = try await prepare(source: source, targetID: targetID)
        var picked: [String: String] = [:]
        for (fieldID, optionID) in choices where !optionID.isEmpty {
            guard let choice = prepared.form.choices.first(where: { $0.id == fieldID }) else { continue }
            guard choice.options.contains(where: { $0.id == optionID }) else {
                throw Failure(kind: .refused, message: "That isn't one of the \(choice.name) options anymore. Reload and pick again.")
            }
            picked[fieldID] = optionID
        }
        let missing = prepared.form.missingChoices(in: picked)
        guard missing.isEmpty else {
            throw Failure(kind: .refused, message: "Choose \(ListFormatter.localizedString(byJoining: missing)) first.")
        }
        if due != nil, !prepared.form.supportsDue {
            throw Failure(kind: .refused, message: "\(prepared.target.name) doesn't take a due date.")
        }
        var task = NewTask(target: prepared.target, kindID: prepared.kindID, title: title, choices: picked)
        task.due = due.map { Due(day: $0.day, time: prepared.form.supportsDueTime ? $0.time : nil) }
        task.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        task.link = link
        if let link, prepared.form.supportsMessageLink, SlackMessageLink(link.absoluteString) != nil { task.messageURL = link }
        do {
            return (try await save(task), prepared)
        } catch {
            throw Failure.from(error, source: source, creating: true)
        }
    }
}

extension String {
    nonisolated var nonEmpty: String? { isEmpty ? nil : self }
}
