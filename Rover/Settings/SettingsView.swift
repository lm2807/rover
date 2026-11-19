import SwiftUI

#if os(macOS)
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var tab = LaunchOptions.settingsTab ?? "jira"

    var body: some View {
        TabView(selection: $tab) {
            Tab("Jira", systemImage: SourceKind.jira.symbol, value: "jira") { JiraSettings() }
            Tab("Slack", systemImage: SourceKind.slack.symbol, value: "slack") { SlackSettings() }
            Tab("Reminders", systemImage: SourceKind.reminders.symbol, value: "reminders") { RemindersSettings() }
            Tab("General", systemImage: "gearshape", value: "general") { GeneralSettings() }
        }
        .scaledFrame(width: 520)
        .frame(minHeight: 460)
    }
}
#endif

/// Status, last sync and problems for one source, plus Disconnect with a plain explanation.
struct ConnectionHeader: View {
    @Environment(TaskStore.self) private var store
    let source: SourceKind
    let connection: ConnectionState
    var disconnectNote: String

    @State private var confirming = false

    var body: some View {
        Section {
            LabeledContent("Status") {
                switch connection {
                case .notConnected:
                    Label("Not connected", systemImage: "circle.dashed").foregroundStyle(.secondary)
                case .connected(let account):
                    Label(account, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.color(for: source))
                case .needsAttention(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                }
            }
            if connection.isConnected {
                let status = store.status[source]
                LabeledContent("Last updated") {
                    Text(status?.lastSync.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet")
                }
                if let problem = status?.authProblem ?? status?.lastError {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Disconnect…", role: .destructive) { confirming = true }
                }
            }
        }
        .confirmationDialog("Disconnect \(source.fullName)?", isPresented: $confirming) {
            Button("Disconnect", role: .destructive) { store.disconnect(source) }
        } message: {
            let unsaved = store.pendingCount(for: source)
            Text(disconnectNote + (unsaved > 0 ? "\n\n\(unsaved) unsaved change\(unsaved == 1 ? "" : "s") will be discarded." : ""))
        }
    }
}

// MARK: - Jira

struct JiraSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL

    @State private var site = ""
    @State private var email = ""
    @State private var token = ""
    @State private var filter = ""
    @State private var editingCredentials = false
    @State private var busy = false
    @State private var message: String?
    @State private var filterMessage: String?

    var body: some View {
        if let jira = app.jira {
            Form {
                ConnectionHeader(source: .jira, connection: jira.connection,
                                 disconnectNote: "Rover will forget your API token and remove Jira issues from this Mac. Nothing changes in Jira.")

                if !jira.connection.isConnected || editingCredentials || store.status[.jira]?.authProblem != nil {
                    Section {
                        TextField("Site", text: $site, prompt: Text("yourcompany.atlassian.net"))
                        TextField("Email", text: $email, prompt: Text("you@yourcompany.com"))
                        SecureField("API token", text: $token)
                        if let message {
                            Text(message).scaledFont(.caption).foregroundStyle(Theme.overdue).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            Button("Create an API Token…") {
                                openURL(URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens")!)
                            }
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                            Button(jira.connection.isConnected ? "Reconnect" : "Connect") { Task { await connect(jira) } }
                                .keyboardShortcut(.defaultAction)
                                .disabled(busy || site.isEmpty || email.isEmpty || token.isEmpty)
                        }
                    } header: {
                        Text(jira.connection.isConnected ? "Reconnect" : "Connect Jira Cloud")
                    } footer: {
                        Text("Use an API token without scopes (Create API token, not Create API token with scopes). Rover checks it with Jira, then keeps it in your Keychain on this Mac. Rover can do what your Jira account can do, and nothing more.")
                            .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Section {
                        Button("Change Account or Token…") { editingCredentials = true }
                    }
                }

                if jira.connection.isConnected {
                    Section {
                        TextField("Issues", text: $filter, prompt: Text(JiraConnector.defaultFilter), axis: .vertical)
                            .scaledFont(.body, design: .monospaced)
                            .lineLimit(1...4)
                        if let filterMessage {
                            Text(filterMessage).scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            Button("Use Default") { filter = JiraConnector.defaultFilter }
                            Spacer()
                            Button("Save Filter") { Task { await saveFilter(jira) } }
                                .disabled(busy || filter == jira.filter)
                        }
                    } header: {
                        Text("Which issues")
                    } footer: {
                        Text("A JQL filter. Rover shows matching issues that are open, plus ones done in the last two weeks. New issues are assigned to you when Jira allows it, so they match the default filter.")
                            .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }

                    JiraTypesSection(counts: jira.typeCounts, hidden: jira.hiddenTypes) { hidden, types in
                        jira.setHidden(hidden, types: types)
                        store.didConnect(.jira)
                    }
                }
            }
            .formStyle(.grouped)
            .onAppear {
                site = jira.site ?? ""
                email = jira.email ?? ""
                filter = jira.filter
            }
        } else {
            SampleJiraTypes()
        }
    }

    private func connect(_ jira: JiraConnector) async {
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await jira.connect(site: site, email: email, token: token)
            token = ""
            editingCredentials = false
            store.didConnect(.jira)
        } catch {
            message = SourceError.from(error, source: .jira).localizedDescription
        }
    }

    private func saveFilter(_ jira: JiraConnector) async {
        busy = true
        defer { busy = false }
        do {
            try await jira.setFilter(filter)
            filter = jira.filter
            filterMessage = "Saved."
            store.didConnect(.jira)
        } catch {
            filterMessage = "Jira didn't accept that filter: \(SourceError.from(error, source: .jira).localizedDescription)"
        }
    }
}

/// A checkbox per Jira issue type seen in your filter's results.
struct JiraTypesSection: View {
    let counts: [String: Int]
    let hidden: Set<String>
    let setHidden: (Bool, [String]) -> Void

    var body: some View {
        // Hidden types stay listed even when none are in the latest results, so they can be turned back on.
        let names = Set(counts.keys).union(hidden).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let shown = names.filter { !hidden.contains($0) }.count
        Section {
            if names.isEmpty {
                Text("Rover lists issue types here after it next updates from Jira.").foregroundStyle(.secondary)
            }
            ForEach(names, id: \.self) { name in
                Toggle(isOn: Binding(get: { !hidden.contains(name) }, set: { setHidden(!$0, [name]) })) {
                    HStack(spacing: 6) {
                        Text(name)
                        Text(counts[name].map { "\($0)" } ?? "none now")
                            .scaledFont(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .toggleStyle(.checkboxOnMac)
            }
        } header: {
            HStack {
                Text("Issue types to show")
                Spacer()
                Button("Select All") { setHidden(false, names) }
                    .disabled(shown == names.count)
                Button("Select None") { setHidden(true, names) }
                    .disabled(shown == 0)
            }
            .buttonStyle(.linkOnMac)
            .scaledFont(.callout)
        } footer: {
            Text("The types in your filter's results, with how many of each. Rover hides unchecked types and doesn't change them in Jira. A type that's new to Rover shows up checked.")
                .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Slack

struct SlackSettings: View {
    /// The message shortcut's ID in the app manifest (the Worker answers it; see worker/src/index.js).
    static let shortcutCallbackID = "rover_add_to_list"
    /// Where Slack sends the shortcut: the rover-slack Worker (Config.xcconfig's ROVER_SLACK_WORKER).
    static let shortcutURL = "https://\(workerHost)/slack/interactivity"
    /// Where Slack sends reactions, for the Rover reacji (the Worker's Event Subscriptions).
    static let eventsURL = "https://\(workerHost)/slack/events"
    private static var workerHost: String { Bundle.main.object(forInfoDictionaryKey: "RoverSlackWorker") as? String ?? "" }
    @Environment(AppModel.self) private var app
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL

    @State private var token = ""
    @State private var busy = false
    @State private var message: String?
    @State private var copied = false
    /// Showing the token field while connected, to put in a new token (after reinstalling the Slack app).
    @State private var replacing = false

    var body: some View {
        if let slack = app.slack {
            Form {
                ConnectionHeader(source: .slack, connection: slack.connection,
                                 disconnectNote: "Rover will forget its Slack token and stop showing Slack tasks. They stay saved for when you reconnect, and nothing changes in Slack.")

                Section {
                    Text("Slack tasks are messages you want to act on. Add one with Add to Rover on any message in Slack, or paste a message link in New Task. Rover keeps them in its rover-slack Worker, so a change on your Mac or iPhone shows on the other within a second or so, and each links back to its message. Nothing changes in Slack.")
                        .scaledFont(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("How Slack works in Rover")
                }

                if !slack.connection.isConnected || store.status[.slack]?.authProblem != nil || replacing {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("1. Create a Slack app from Rover's manifest (it asks to read messages you add, and adds the Add to Rover shortcut).")
                            HStack {
                                Button(copied ? "Copied" : "Copy Manifest") {
                                    Clipboard.copy(Self.manifest)
                                    copied = true
                                }
                                Button("Open Slack Apps…") { openURL(URL(string: "https://api.slack.com/apps?new_app=1")!) }
                            }
                            Text("2. Choose From a manifest, paste it, then install it. On Enterprise Grid, install it to the organization (an org admin can) and add it to the workspaces you use, so its shortcut works in all of them.")
                            Text("3. Copy the User OAuth Token from OAuth & Permissions and paste it here.")
                        }
                        .scaledFont(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        SecureField("User OAuth Token", text: $token, prompt: Text("xoxp-…"))
                        if let message {
                            Text(message).scaledFont(.caption).foregroundStyle(Theme.overdue).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                            if replacing {
                                Button("Cancel") {
                                    replacing = false
                                    token = ""
                                    message = nil
                                }
                            }
                            Button(slack.connection.isConnected ? "Reconnect" : "Connect") { Task { await connect(slack) } }
                                .keyboardShortcut(.defaultAction)
                                .disabled(busy || token.isEmpty)
                        }
                    } header: {
                        Text("Connect Slack")
                    } footer: {
                        Text("Reinstalling the Slack app with new permissions gives you a new token: put it here and in the Worker (wrangler secret put SLACK_USER_TOKEN), since the two have to match. The token stays in iCloud Keychain. Rover uses it to read a linked message's text, and to prove to the Worker that your Slack tasks are yours.")
                            .scaledFont(.caption).foregroundStyle(.secondary)
                    }
                }

                if slack.connection.isConnected && !replacing && store.status[.slack]?.authProblem == nil {
                    Section {
                        HStack {
                            Text("Connected with a User OAuth Token.").scaledFont(.callout)
                            Spacer()
                            Button("Use a New Token…") { replacing = true }
                        }
                    }
                }

                if slack.connection.isConnected {
                    if let problem = slack.importProblem {
                        Section {
                            Label(problem, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    SlackShortcutSection()
                }
            }
            .formStyle(.grouped)
        } else {
            Form {
                Section { Text("Sample Slack (-sampleData).").scaledFont(.caption).foregroundStyle(.secondary) }
                SlackShortcutSection()
            }
            .formStyle(.grouped)
        }
    }

    private func connect(_ slack: SlackConnector) async {
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await slack.connect(token: token)
            token = ""
            replacing = false
            store.didConnect(.slack)
        } catch {
            message = SourceError.from(error, source: .slack).localizedDescription
        }
    }

    /// The user-token scopes Rover uses (reading messages you add, their authors' names and
    /// channels' names, the Rover reacji: hearing them and taking them off again, and posting a note
    /// only you see when one finds the message already in Rover), plus the
    /// message shortcut, which Slack requires a bot user and the bot `commands` scope for; Rover
    /// never uses the bot token. Slack sends your reactions to the Worker (user events), which
    /// ignores any but the Rover reacji, and anyone else's.
    /// Slack sends the shortcut to the rover-slack Worker (worker/), so it works any time.
    /// Org-ready, so on Enterprise Grid it can be installed for the whole org: a
    /// workspace-only install offers the shortcut only in that workspace's channels.
    static let manifest = """
    display_information:
      name: Rover
      description: Adds Slack messages to Rover as tasks, linked back to the message.
    features:
      bot_user:
        display_name: Rover
        always_online: false
      shortcuts:
        - name: Add to Rover
          type: message
          callback_id: \(SlackSettings.shortcutCallbackID)
          description: Add this message to Rover as a Slack task
    oauth_config:
      scopes:
        bot:
          - commands
        user:
          - users:read
          - channels:history
          - groups:history
          - im:history
          - mpim:history
          - channels:read
          - groups:read
          - reactions:read
          - reactions:write
          - chat:write
    settings:
      event_subscriptions:
        request_url: \(SlackSettings.eventsURL)
        user_events:
          - reaction_added
      interactivity:
        is_enabled: true
        request_url: \(SlackSettings.shortcutURL)
      org_deploy_enabled: true
      socket_mode_enabled: false
      token_rotation_enabled: false
    """
}


// MARK: - Reminders

/// A checkbox per Reminders list, grouped by account when there's more than one.
struct ReminderListsSection: View {
    let lists: [RemindersConnector.ReminderList]
    let setIncluded: (Bool, [String]) -> Void

    var body: some View {
        let accounts = Dictionary(grouping: lists, by: \.account)
        let names = accounts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let shown = lists.filter(\.isIncluded).count
        Section {
            if lists.isEmpty {
                Text("There are no lists in Reminders yet.").foregroundStyle(.secondary)
            }
            ForEach(names, id: \.self) { name in
                if names.count > 1 {
                    Text(name).scaledFont(.caption, weight: .semibold).foregroundStyle(.secondary)
                }
                ForEach(accounts[name] ?? []) { list in
                    Toggle(isOn: Binding(get: { list.isIncluded }, set: { setIncluded($0, [list.id]) })) {
                        HStack(spacing: 6) {
                            Text(list.title)
                            if !list.isWritable { Text("Read-only").scaledFont(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .toggleStyle(.checkboxOnMac)
                }
            }
        } header: {
            HStack {
                Text("Lists to sync")
                Spacer()
                Button("Select All") { setIncluded(true, lists.map(\.id)) }
                    .disabled(shown == lists.count)
                Button("Select None") { setIncluded(false, lists.map(\.id)) }
                    .disabled(shown == 0)
            }
            .buttonStyle(.linkOnMac)
            .scaledFont(.callout)
        } footer: {
            Text("\(shown) of \(lists.count) lists sync. Rover hides unchecked lists and doesn't change them. New lists you make in Reminders are checked automatically.")
                .scaledFont(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct RemindersSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var message: String?

    var body: some View {
        if let reminders = app.reminders {
            Form {
                ConnectionHeader(source: .reminders, connection: reminders.connection,
                                 disconnectNote: "Rover will stop reading Reminders and remove them from its list. Your reminders don't change. To take away Rover's access entirely, turn it off in System Settings › Privacy & Security › Reminders.")

                if !reminders.connection.isConnected {
                    Section {
                        Text("Rover asks macOS for access to your reminders, so it can show them and save your changes back to Reminders. macOS only offers full access for reminders; you can turn it off at any time in System Settings.")
                            .scaledFont(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        if let message {
                            Text(message).scaledFont(.caption).foregroundStyle(Theme.overdue)
                        }
                        HStack {
                            Spacer()
                            Button("Connect Reminders") { Task { await connect(reminders) } }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                } else if case .needsAttention = reminders.connection {
                    Section {
                        Button("Open Privacy Settings…") { openURL(RemindersConnector.privacySettingsURL) }
                        Button("Check Again") {
                            reminders.refreshAuthorization()
                            store.didConnect(.reminders)
                        }
                    }
                } else {
                    ReminderListsSection(lists: reminders.allLists) { included, ids in
                        reminders.setIncluded(included, lists: ids)
                        store.didConnect(.reminders)
                    }
                }
            }
            .formStyle(.grouped)
            .onAppear { reminders.refreshAuthorization() }
        } else {
            SampleReminderLists()
        }
    }

    private func connect(_ reminders: RemindersConnector) async {
        message = nil
        do {
            try await reminders.connect()
            store.didConnect(.reminders)
        } catch {
            message = SourceError.from(error, source: .reminders).localizedDescription
        }
    }
}

// MARK: - General

#if os(macOS)
struct GeneralSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        @Bindable var window = app.window
        Form {
            Section("Refresh") {
                Picker("Check Jira and Slack", selection: $app.refreshMinutes) {
                    Text("Every 5 minutes").tag(5)
                    Text("Every 15 minutes").tag(15)
                    Text("Every 30 minutes").tag(30)
                    Text("Only when I refresh").tag(0)
                }
                Text("Jira doesn't notify Rover of changes, so Rover checks it on this schedule while it's open, and when you press ⌘R. Slack tasks and Reminders update right away.")
                    .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            NotificationsSection()
            Section("Text size") {
                @Bindable var ui = app.ui
                HStack(spacing: 10) {
                    Image(systemName: "textformat.size.smaller").accessibilityHidden(true)
                    Slider(value: Binding(get: { Double(ui.textSizeIndex) }, set: { ui.textSizeIndex = Int($0.rounded()) }),
                           in: 0...Double(TextScale.steps.count - 1), step: 1) {
                        Text("Text size")
                    }
                    .labelsHidden()
                    Image(systemName: "textformat.size.larger").accessibilityHidden(true)
                    Text(TextScale.label(ui.textSizeIndex))
                        .monospacedDigit()
                        .frame(minWidth: 44, alignment: .trailing)
                }
                .accessibilityValue(TextScale.label(ui.textSizeIndex))
                Text("Also in View › Bigger Text (⌘=) and Smaller Text (⌘−). ⌘0 goes back to the default.")
                    .scaledFont(.caption).foregroundStyle(.secondary)
            }
            QuickAddSection()
            Section("Window") {
                Toggle("Keep Rover on top of other windows", isOn: $window.keepOnTop)
                Text("Narrow windows show the portrait panel; widen the window (or choose View › Horizontal Layout) for the sidebar and detail layout. Rover remembers each size.")
                    .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Your data") {
                Text("Rover keeps a copy of your tasks on this Mac so it can show them offline, and keeps changes that haven't saved yet until their source confirms them. Tokens are in iCloud Keychain and connection settings in iCloud, so Rover on your iPhone uses the same connections; both are end-to-end encrypted or private to your Apple Account. Nothing else is sent anywhere except to Jira and Slack themselves.")
                    .scaledFont(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}
#endif

/// Made-up issue types so the type checkboxes can be seen with -sampleData.
private struct SampleJiraTypes: View {
    @State private var hidden: Set<String> = ["Sub-task"]

    var body: some View {
        Form {
            Section { Text("Sample Jira (-sampleData).").scaledFont(.caption).foregroundStyle(.secondary) }
            JiraTypesSection(counts: ["Task": 12, "Sub-task": 7, "Epic": 2, "Bug": 3, "[System] Service request": 4],
                             hidden: hidden) { isHidden, types in
                if isHidden { hidden.formUnion(types) } else { hidden.subtract(types) }
            }
        }
        .formStyle(.grouped)
    }
}


/// Made-up lists so the list picker can be tried with -sampleData.
private struct SampleReminderLists: View {
    @State private var lists: [RemindersConnector.ReminderList] = [
        .init(id: "1", title: "Personal", account: "iCloud", isWritable: true, isIncluded: true),
        .init(id: "2", title: "Grocery", account: "iCloud", isWritable: true, isIncluded: false),
        .init(id: "3", title: "Travel", account: "iCloud", isWritable: true, isIncluded: true),
        .init(id: "4", title: "Family", account: "iCloud", isWritable: false, isIncluded: true),
        .init(id: "5", title: "Tasks", account: "Exchange", isWritable: true, isIncluded: true),
    ]

    var body: some View {
        Form {
            Section { Text("Sample lists (-sampleData). Your real lists show here when Reminders is connected.").scaledFont(.caption).foregroundStyle(.secondary) }
            ReminderListsSection(lists: lists) { included, ids in
                for index in lists.indices where ids.contains(lists[index].id) { lists[index].isIncluded = included }
            }
        }
        .formStyle(.grouped)
    }
}

struct SampleNote: View {
    var body: some View {
        ContentUnavailableView("Sample Data", systemImage: "testtube.2",
                               description: Text("Rover is showing made-up tasks (-sampleData), so there's nothing to connect."))
    }
}
