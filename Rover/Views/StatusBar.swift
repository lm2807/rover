import SwiftUI

/// The bottom line: when Rover last heard from the sources, and anything that needs attention.
struct StatusBar: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.showSettings) private var openSettings

    var body: some View {
        HStack(spacing: 6) {
            status
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            let unsaved = store.pending.values.filter { if case .saving = $0.state { false } else { true } }.count
            if unsaved > 0 {
                Label("\(unsaved) unsaved", systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.warning)
                    .help("Changes that haven't been saved to their source yet. Select one to retry or discard it.")
            }
        }
        .scaledFont(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.panel.opacity(0.6))
    }

    @ViewBuilder
    private var status: some View {
        let problems = store.connectedSources.compactMap { source in
            (store.status[source]?.authProblem ?? store.status[source]?.lastError).map { (source, $0) }
        }
        let attention = store.connectedSources.filter { store.connector(for: $0)?.connection.isUsable == false }
        if !store.isOnline {
            Label(offlineText, systemImage: "wifi.slash")
        } else if store.isSyncing {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Updating…")
            }
        } else if let source = attention.first ?? problems.first(where: { store.status[$0.0]?.authProblem != nil })?.0 {
            Button {
                openSettings()
            } label: {
                Label("\(source.fullName) needs reconnecting", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
            }
            .buttonStyle(.plain)
            .help(store.status[source]?.authProblem ?? store.connector(for: source).map { "\($0.connection)" } ?? "")
        } else if let (source, message) = problems.first {
            Label("Couldn't update \(source.name)", systemImage: "exclamationmark.triangle")
                .foregroundStyle(Theme.warning)
                .help(message)
        } else if let last = store.lastSync {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Label("Updated \(last.formatted(.relative(presentation: .named)))", systemImage: "checkmark.circle")
            }
            .help("Jira and Slack update on refresh (every few minutes, or ⌘R). Reminders updates right away.")
        } else {
            Text("Not updated yet")
        }
    }

    private var offlineText: String {
        guard let last = store.lastSync else { return "Offline" }
        return "Offline · showing your copy from \(last.formatted(date: .omitted, time: .shortened))"
    }
}

/// First run: nothing connected yet.
struct WelcomeView: View {
    @Environment(\.showSettings) private var openSettings

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image("RoverMark")
                .resizable()
                .scaledToFit()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Rover").scaledFont(.largeTitle, weight: .semibold)
                Text("Your tasks, wherever they live.")
                    .scaledFont(.title3)
                    .foregroundStyle(.secondary)
            }
            Text("Connect Jira, Slack Lists or Apple Reminders to see their tasks together. Each one stays the source of truth: when you change a task here, Rover saves it there.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 320)
            Button("Connect a Source…") { openSettings() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Spacer()
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
