import SwiftUI

/// Settings on iPhone: the same connection pages as the Mac. Connections made on
/// either device appear on the other through iCloud.
struct PhoneSettingsView: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(SourceKind.allCases) { source in
                        NavigationLink(value: source.rawValue) {
                            LabeledContent {
                                Text(summary(source))
                            } label: {
                                Label(source.fullName, systemImage: source.symbol)
                            }
                        }
                    }
                } header: {
                    Text("Sources")
                } footer: {
                    Text("Jira and Slack connections sync with Rover on your Mac through iCloud: tokens in iCloud Keychain, which is end-to-end encrypted, and settings in your iCloud account. Reminders uses the lists on this iPhone.")
                }
                QuickAddSection()
                NotificationsSection()
                Section("Your data") {
                    Text("Rover keeps a copy of your tasks on this iPhone so it can show them offline, and keeps changes that haven't saved yet until their source confirms them. Nothing is sent anywhere except to Jira and Slack themselves.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { page in
                Group {
                    switch page {
                    case "slack": SlackSettings()
                    case "reminders": RemindersSettings()
                    default: JiraSettings()
                    }
                }
                .navigationTitle(SourceKind(rawValue: page)?.fullName ?? "")
                .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func summary(_ source: SourceKind) -> String {
        switch store.connector(for: source)?.connection {
        case .connected: "Connected"
        case .needsAttention: "Needs attention"
        default: "Not connected"
        }
    }
}
