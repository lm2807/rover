import SwiftUI

/// "Add to Rover" in Slack's message menu, and the Rover reacji, on any device, any time. Slack
/// sends both to the rover-slack Worker (worker/), which saves the message as a Slack task. This
/// section explains the one-time setup and checks the Worker.
struct SlackShortcutSection: View {
    @Environment(\.openURL) private var openURL
    @State private var copied = false
    @State private var status: Status = .checking

    enum Status: Equatable {
        case checking, ready, missingSecrets, unreachable(String)
    }

    var body: some View {
        Section {
            statusLabel
            VStack(alignment: .leading, spacing: 6) {
                Text("In Slack, on a message choose More actions (⋯ on the Mac, press and hold on iPhone), then Add to Rover. It becomes a Slack task, linked back to the message, in Rover on your Mac and iPhone at once.")
                Text("Faster: react with :rover: (no due date), :rover-1h:, :rover-3h:, :rover-tomorrow: or :rover-monday: (9 AM). Rover takes the reaction off again straight away, so others barely see it. On a message already in Rover, a different one moves its due date; Rover tells you so (and about anything that goes wrong) in a note only you see.")
                Text("Setup, once: in your Rover Slack app, open App Manifest, replace it with Rover's, save, and reinstall the app when Slack asks. For the reactions, add the five custom emoji from worker/emoji in Rover's repository, with those names.")
                HStack {
                    Button(copied ? "Copied" : "Copy Manifest") {
                        Clipboard.copy(SlackSettings.manifest)
                        copied = true
                    }
                    Button("Open Slack Apps…") { openURL(URL(string: "https://api.slack.com/apps")!) }
                }
                .buttonStyle(.borderless)
            }
            .scaledFont(.callout)
            .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Message shortcut")
        } footer: {
            Text("A small Cloudflare Worker answers the shortcut and the reactions, so they work even when Rover isn't open. It keeps your Slack tasks and your Slack token (as a secret), and only acts for you, even though Slack shows the shortcut to everyone in the org.")
                .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .task { await check() }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch status {
        case .checking:
            Label("Checking the shortcut's Worker…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
        case .ready:
            Label("Ready, any time, from any device.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .missingSecrets:
            Label("The Worker is up but doesn't have its Slack secrets yet. See README › Add to Rover.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
        case .unreachable(let reason):
            Label("Rover couldn't reach the shortcut's Worker. \(reason)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
        }
    }

    private func check() async {
        guard let url = URL(string: SlackSettings.shortcutURL)?.deletingLastPathComponent().deletingLastPathComponent() else { return }
        do {
            let (_, response) = try await URLSession.shared.data(from: url)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: status = .ready
            case 503: status = .missingSecrets
            case let code: status = .unreachable("It answered HTTP \(code ?? 0).")
            }
        } catch {
            status = .unreachable(error.localizedDescription)
        }
    }
}
