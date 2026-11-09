import SwiftUI

/// Where Siri, the share sheet and Tinycast put a task when you don't say: a service and
/// its project or list. Synced between devices.
struct QuickAddSection: View {
    @Environment(TaskStore.self) private var store
    @State private var source = CreateDefaults.quickSource()
    @State private var targets: [CreateTarget] = []
    @State private var targetID: String?
    @State private var loading = false
    @State private var problem: String?

    private var usable: [SourceKind] {
        store.connectedSources.filter { store.connector(for: $0)?.connection.isUsable == true }
    }

    var body: some View {
        Section {
            Picker("Service", selection: $source) {
                ForEach(SourceKind.allCases) { Text($0.fullName).tag($0) }
            }
            Picker(source.containerNoun.capitalized, selection: $targetID) {
                if targets.isEmpty { Text(loading ? "Loading…" : "None available").tag(String?.none) }
                ForEach(targets) { Text($0.name).tag(Optional($0.id)) }
            }
            .disabled(targets.isEmpty)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Quick Add")
        } footer: {
            Text("Where Siri (\u{201C}Add a task in Rover\u{201D}) and the share sheet add tasks unless you choose otherwise.")
        }
        .task(id: source) { await load() }
        .onChange(of: source) { _, source in UserDefaults.rover.set(source.rawValue, forKey: "quickAdd.source") }
        .onChange(of: targetID) { _, id in
            guard let id else { return }
            UserDefaults.rover.set(id, forKey: "quickAdd.target.\(source.rawValue)")
        }
    }

    private func load() async {
        targets = []
        targetID = nil
        problem = nil
        guard let connector = store.connector(for: source), connector.connection.isUsable else {
            problem = "\(source.fullName) isn't connected."
            return
        }
        loading = true
        defer { loading = false }
        do {
            targets = try await connector.createTargets()
            targetID = CreateDefaults.quickTarget(in: targets, source: source)?.id
        } catch {
            problem = SourceError.from(error, source: source).localizedDescription
        }
    }
}
