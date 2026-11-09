import SwiftUI

/// The share sheet's form: the task, where it goes (Quick Add's service and project to start),
/// any dropdowns that project takes, and the shared link, which goes into the task.
struct ShareForm: View {
    let shared: Shared
    var done: () -> Void
    var cancel: () -> Void

    @State private var creator = RoverServices.creator()
    @State private var title: String
    @State private var source: SourceKind = CreateDefaults.quickSource()
    @State private var targets: [CreateTarget] = []
    @State private var targetID: String?
    @State private var form: CreateForm?
    @State private var choices: [String: String] = [:]
    @State private var loading = false
    @State private var saving = false
    @State private var problem: String?
    @State private var added: String?

    init(shared: Shared, done: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.shared = shared
        self.done = done
        self.cancel = cancel
        _title = State(initialValue: shared.suggestedTitle)
    }

    private var usable: [SourceKind] {
        SourceKind.allCases.filter { creator.connectors[$0]?.connection.isUsable == true }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What needs doing", text: $title, axis: .vertical)
                        .lineLimit(1...4)
                    if let link = shared.link {
                        Label(link.host() ?? link.absoluteString, systemImage: "link")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } footer: {
                    if shared.link != nil { Text(linkNote) }
                }
                if usable.isEmpty {
                    Section {
                        Text("Open Rover to connect Jira, Slack or Reminders first.").foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Picker("Service", selection: $source) {
                            ForEach(usable) { Text($0.fullName).tag($0) }
                        }
                        Picker(source.containerNoun.capitalized, selection: $targetID) {
                            if targets.isEmpty { Text(loading ? "Loading…" : "None available").tag(String?.none) }
                            ForEach(targets) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .disabled(targets.isEmpty)
                        ForEach(form?.choices ?? []) { choice in
                            Picker(choice.name, selection: Binding(get: { choices[choice.id] }, set: { choices[choice.id] = $0 })) {
                                Text(choice.required ? "Choose…" : "None").tag(String?.none)
                                ForEach(choice.options) { Text($0.name).tag(Optional($0.id)) }
                            }
                        }
                    }
                }
                if let problem {
                    Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning) }
                }
                if let added {
                    Section { Label(added, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.signal) }
                }
            }
            .navigationTitle("Add to Rover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { cancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await add() }
                    } label: {
                        if saving { ProgressView() } else { Text("Add") }
                    }
                    .disabled(!canAdd)
                }
            }
        }
        .task {
            if !usable.contains(source) { source = usable.first ?? source }
            await loadTargets()
        }
        .onChange(of: source) { Task { await loadTargets() } }
        .onChange(of: targetID) { Task { await loadForm() } }
    }

    private var canAdd: Bool {
        !saving && added == nil && targetID != nil && form != nil
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && form?.missingChoices(in: choices).isEmpty == true
    }

    private var linkNote: String {
        switch source {
        case .jira: "The link goes in the issue's description."
        case .reminders: "The link is saved with the reminder."
        case .slack: shared.link.flatMap { SlackMessageLink($0.absoluteString) } != nil
            ? "The List item links to this message, if the List has a Message or Link column."
            : "Slack Lists only keep links to Slack messages, so this link isn't saved."
        }
    }

    private func loadTargets() async {
        targets = []
        targetID = nil
        form = nil
        problem = nil
        guard let connector = creator.connectors[source], connector.connection.isUsable else { return }
        loading = true
        defer { loading = false }
        do {
            targets = try await connector.createTargets()
            targetID = CreateDefaults.quickTarget(in: targets, source: source)?.id
        } catch {
            problem = SourceError.from(error, source: source).localizedDescription
        }
    }

    private func loadForm() async {
        form = nil
        guard let targetID else { return }
        do {
            let prepared = try await creator.prepare(source: source, targetID: targetID)
            form = prepared.form
            choices = Dictionary(uniqueKeysWithValues: prepared.form.choices.compactMap { choice in
                choice.defaultID.map { (choice.id, $0) }
            })
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func add() async {
        saving = true
        problem = nil
        defer { saving = false }
        do {
            let (item, prepared) = try await creator.create(title: title, source: source, targetID: targetID, choices: choices,
                                                            notes: shared.notes, link: shared.link)
            added = "Added to \(prepared.target.name)" + (item.reference.map { " as \($0)" } ?? "")
            try? await Task.sleep(for: .seconds(1))
            done()
        } catch {
            problem = error.localizedDescription
        }
    }
}
