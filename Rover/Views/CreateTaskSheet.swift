import SwiftUI

/// Creates a task in the source the user picks, showing only the fields that
/// source takes. Nothing appears in the list until the source confirms it.
struct CreateTaskSheet: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.dismiss) private var dismiss
    var preset: SourceKind?

    @State private var source: SourceKind?
    @State private var targets: [CreateTarget] = []
    @State private var targetID: String?
    @State private var kinds: [CreateTarget.Kind] = []
    @State private var kindID: String?
    @State private var form: CreateForm?
    /// Picked options by `CreateChoice` ID.
    @State private var choices: [String: String] = [:]
    @State private var title = ""
    @State private var hasDue = false
    @State private var dueDate = Date.now
    @State private var hasTime = false
    @State private var messageLink = ""
    @State private var messageStatus: String?
    @State private var loading = false
    @State private var creating = false
    @State private var error: String?

    private var usableSources: [SourceKind] {
        store.connectedSources.filter { store.connector(for: $0)?.connection.isUsable == true }
    }
    private var target: CreateTarget? { targets.first { $0.id == targetID } }

    var body: some View {
        layout
        .task {
            source = preset.flatMap { usableSources.contains($0) ? $0 : nil }
                ?? UserDefaults.rover.string(forKey: "create.lastSource").flatMap(SourceKind.init(rawValue:)).flatMap { usableSources.contains($0) ? $0 : nil }
                ?? usableSources.first
        }
        .onChange(of: source) { Task { await loadTargets() } }
        .onChange(of: targetID) { Task { await loadKinds() } }
        .onChange(of: kindID) { Task { await loadForm() } }
        .onChange(of: messageLink) { messageStatus = nil }
    }

    #if os(macOS)
    private var layout: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Task").scaledFont(.headline)

            Picker("Create in", selection: $source) {
                ForEach(usableSources) { source in
                    Label(source.fullName, systemImage: source.symbol).tag(Optional(source))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Form {
                fields
            }
            .formStyle(.grouped)

            messages

            HStack {
                if let source, let target {
                    Text("Creates in \(source.name) · \(target.name)")
                        .scaledFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task { await create() }
                } label: {
                    if creating { ProgressView().controlSize(.small) } else { Text(error == nil ? "Create" : "Try Again") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
            }
        }
        .padding(20)
        .scaledFrame(width: 420)
        .frame(minHeight: 440)
    }
    #else
    private var layout: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Create in", selection: $source) {
                        ForEach(usableSources) { source in
                            Label(source.fullName, systemImage: source.symbol).tag(Optional(source))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                fields
                Section {
                    messages
                } footer: {
                    if let source, let target { Text("Creates in \(source.name) · \(target.name)") }
                }
            }
            .navigationTitle("New Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await create() }
                    } label: {
                        if creating { ProgressView() } else { Text(error == nil ? "Create" : "Try Again") }
                    }
                    .disabled(!canCreate)
                }
            }
        }
    }
    #endif

    @ViewBuilder
    private var fields: some View {
        Section {
            Picker(source.map { $0.containerNoun.capitalized } ?? "Place", selection: $targetID) {
                if targets.isEmpty { Text(loading ? "Loading…" : "None available").tag(String?.none) }
                ForEach(targets) { Text($0.name).tag(Optional($0.id)) }
            }
            .disabled(targets.isEmpty)
            if !kinds.isEmpty {
                Picker("Issue type", selection: $kindID) {
                    ForEach(kinds) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            ForEach(form?.choices ?? []) { choice in
                Picker(choice.name, selection: Binding(get: { choices[choice.id] }, set: { choices[choice.id] = $0 })) {
                    Text(choice.required ? "Choose…" : "None").tag(String?.none)
                    ForEach(choice.options) { Text($0.name).tag(Optional($0.id)) }
                }
            }
        }
        Section {
            TextField("Title", text: $title, axis: .vertical)
                .lineLimit(1...4)
            if form?.supportsDue == true {
                Toggle("Due date", isOn: $hasDue)
                if hasDue {
                    DatePicker("Date", selection: $dueDate, displayedComponents: hasTime ? [.date, .hourAndMinute] : .date)
                    if form?.supportsDueTime == true { Toggle("Time", isOn: $hasTime) }
                }
            } else if form != nil {
                Text("\(target?.name ?? "This") doesn't take a due date.")
                    .scaledFont(.caption).foregroundStyle(.secondary)
            }
        }
        if source == .slack {
            Section {
                TextField("Slack message link (optional)", text: $messageLink)
                    .onSubmit { Task { await useMessage() } }
                if let messageStatus {
                    Text(messageStatus).scaledFont(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text(form?.supportsMessageLink == false
                     ? "This List has no Message or Link column, so Rover can't link the item to a message."
                     : "In Slack, choose Copy link on a message. The new List item links back to it; the message itself doesn't change.")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var messages: some View {
        if let form {
            ForEach(form.blockers, id: \.self) { blocker in
                Label(blocker, systemImage: "exclamationmark.triangle")
                    .scaledFont(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = form.note {
                Label(note, systemImage: "info.circle")
                    .scaledFont(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if let error {
            Label(error, systemImage: "xmark.octagon")
                .scaledFont(.callout)
                .foregroundStyle(Theme.overdue)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isStaticText)
        }

    }

    private var canCreate: Bool {
        !creating && target != nil && form != nil && form?.blockers.isEmpty == true
            && form?.missingChoices(in: choices).isEmpty == true
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (messageLink.isEmpty || SlackMessageLink(messageLink) != nil)
    }

    private func loadTargets() async {
        guard let source, let connector = store.connector(for: source) else { return }
        targets = []; kinds = []; form = nil; error = nil; targetID = nil
        loading = true
        defer { loading = false }
        do {
            targets = try await connector.createTargets()
            let last = UserDefaults.rover.string(forKey: "create.lastTarget.\(source.rawValue)")
            targetID = targets.first { $0.id == last }?.id ?? targets.first?.id
            if targets.isEmpty {
                error = source == .slack ? "Add a Slack List in Settings first." : "There's nowhere Rover can create a task in \(source.name)."
            }
        } catch {
            self.error = SourceError.from(error, source: source).localizedDescription
        }
    }

    private func loadKinds() async {
        guard let target, let connector = store.connector(for: target.source) else { return }
        kinds = []; form = nil; kindID = nil
        do {
            kinds = try await connector.createKinds(for: target)
            kindID = CreateDefaults.kindID(in: kinds, for: target)
            if kinds.isEmpty { await loadForm() }
        } catch {
            self.error = SourceError.from(error, source: target.source).localizedDescription
        }
    }

    private func loadForm() async {
        guard let target, let connector = store.connector(for: target.source) else { return }
        do {
            form = try await connector.createForm(for: target, kindID: kindID)
            choices = Dictionary(uniqueKeysWithValues: (form?.choices ?? []).compactMap { choice in
                choice.defaultID.map { (choice.id, $0) }
            })
            error = nil
            if form?.supportsDueTime != true { hasTime = false }
        } catch {
            self.error = SourceError.from(error, source: target.source).localizedDescription
        }
    }

    /// Fills the title from the linked message's text.
    private func useMessage() async {
        guard let link = SlackMessageLink(messageLink) else {
            messageStatus = messageLink.isEmpty ? nil : "That isn't a Slack message link."
            return
        }
        guard let slack = store.connector(for: .slack) as? SlackConnector else { return }
        messageStatus = "Reading the message…"
        do {
            let text = try await slack.messageText(link)
            if title.isEmpty { title = text }
            messageStatus = "Linked to the message."
        } catch {
            messageStatus = SourceError.from(error, source: .slack).localizedDescription
        }
    }

    private func create() async {
        guard let source, let target else { return }
        creating = true
        error = nil
        defer { creating = false }
        let due = hasDue && form?.supportsDue == true
            ? Due(day: CalendarDay(dueDate), time: hasTime && form?.supportsDueTime == true ? dueDate : nil) : nil
        let message = form?.supportsMessageLink == true ? SlackMessageLink(messageLink)?.url : nil
        let task = NewTask(target: target, kindID: kindID, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                           due: due, messageURL: message, choices: choices)
        do {
            let item = try await store.create(task)
            let defaults = UserDefaults.rover
            defaults.set(source.rawValue, forKey: "create.lastSource")
            defaults.set(target.id, forKey: "create.lastTarget.\(source.rawValue)")
            if let kindID { defaults.set(kindID, forKey: "create.lastKind.\(target.id)") }
            ui.selection = item.id
            ui.showToast("Created in \(source.name)")
            dismiss()
        } catch {
            self.error = "\(source.name) didn't create it. \(error.localizedDescription)"
        }
    }
}
