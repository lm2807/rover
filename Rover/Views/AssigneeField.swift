import SwiftUI

/// Who a task is assigned to, with a search that suggests people as you type
/// (Jira's assignable users for the issue, or Slack's member directory).
struct AssigneeField: View {
    let source: SourceKind
    /// Who the source has assigned now.
    let original: [Person]
    @Binding var selection: Person?
    @Binding var touched: Bool
    let me: Person?
    var support: Support
    let search: (String) async throws -> [Person]

    @State private var query = ""
    @State private var results: [Person] = []
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        Section {
            LabeledContent("Assignee") {
                HStack(spacing: 8) {
                    Text(current)
                        .foregroundStyle(selection == nil && !(original.count > 1 && !touched) ? .secondary : .primary)
                        .lineLimit(1)
                    if let me, selection?.id != me.id {
                        Button("Assign to Me") { choose(me) }
                    }
                    if selection != nil || (!touched && !original.isEmpty) {
                        Button("Unassign") { choose(nil) }
                    }
                }
                .buttonStyle(.linkOnMac)
            }
            .disabled(!support.isSupported)

            if support.isSupported {
                TextField("Assign to", text: $query, prompt: Text("Search by name"))
                ForEach(results) { person in
                    Button { choose(person) } label: {
                        HStack {
                            Text(person.name)
                            if let detail = person.detail {
                                Text(detail).scaledFont(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if person.id == selection?.id { Image(systemName: "checkmark").foregroundStyle(.secondary) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                if searching {
                    ProgressView().controlSize(.small)
                } else if let error {
                    Text(error).scaledFont(.caption).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                } else if !query.trimmingCharacters(in: .whitespaces).isEmpty && results.isEmpty {
                    Text(source == .jira ? "No one who can be assigned this issue matches." : "No one in your workspace matches.")
                        .scaledFont(.caption).foregroundStyle(.secondary)
                }
            } else if let reason = support.reason {
                Text(reason).scaledFont(.caption).foregroundStyle(.secondary)
            }
        } footer: {
            if original.count > 1 && support.isSupported {
                Text("\(original.count) people are assigned in Slack. Choosing someone replaces them all.")
                    .scaledFont(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: query) { await lookUp() }
        .onAppear { if let text = LaunchOptions.assigneeSearch { query = text } }
    }

    private var current: String {
        if touched { return selection?.name ?? "Unassigned" }
        if original.isEmpty { return "Unassigned" }
        return ListFormatter.localizedString(byJoining: original.map(\.name))
    }

    private func choose(_ person: Person?) {
        selection = person
        touched = true
        query = ""
        results = []
    }

    private func lookUp() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            results = []
            error = nil
            return
        }
        // Wait for a pause in typing before asking the source.
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await search(text)
            guard !Task.isCancelled else { return }
            results = found
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            self.error = SourceError.from(error, source: source).localizedDescription
        }
    }
}
