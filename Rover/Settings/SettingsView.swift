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
    /// The message shortcut's ID in the app manifest (the Mac listens for it; see SlackShortcutListener).
    static let shortcutCallbackID = "rover_add_to_list"
    @Environment(AppModel.self) private var app
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL

    @State private var token = ""
    @State private var listLink = ""
    @State private var busy = false
    @State private var message: String?
    @State private var listMessage: String?
    @State private var copied = false

    var body: some View {
        if let slack = app.slack {
            Form {
                ConnectionHeader(source: .slack, connection: slack.connection,
                                 disconnectNote: "Rover will forget its Slack token and your Lists, and remove Slack items from this Mac. Nothing changes in Slack. You can also remove Rover's Slack app from your workspace.")

                Section {
                    Text("Rover shows items from the Slack Lists you add here. Completing or editing one changes it in the List in Slack. Slack messages aren't tasks on their own: to track one, create a List item from it in New Task, and the item links back to the message.")
                        .scaledFont(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("How Slack works in Rover")
                }

                if !slack.connection.isConnected || store.status[.slack]?.authProblem != nil {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("1. Create a Slack app from Rover's manifest (it asks only for Lists and message-reading permissions).")
                            HStack {
                                Button(copied ? "Copied" : "Copy Manifest") {
                                    Clipboard.copy(Self.manifest)
                                    copied = true
                                }
                                Button("Open Slack Apps…") { openURL(URL(string: "https://api.slack.com/apps?new_app=1")!) }
                            }
                            Text("2. Choose From a manifest, paste it, then Install to Workspace.")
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
                            Button(slack.connection.isConnected ? "Reconnect" : "Connect") { Task { await connect(slack) } }
                                .keyboardShortcut(.defaultAction)
                                .disabled(busy || token.isEmpty)
                        }
                    } header: {
                        Text("Connect Slack")
                    } footer: {
                        Text("Lists need a paid Slack plan. The token stays in your Keychain on this Mac.")
                            .scaledFont(.caption).foregroundStyle(.secondary)
                    }
                }

                if slack.connection.isConnected {
                    Section {
                        if slack.lists.isEmpty {
                            Text("No Lists yet.").foregroundStyle(.secondary)
                        }
                        ForEach(slack.lists) { list in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(list.title)
                                    if let error = slack.listErrors[list.id] {
                                        Label(error, systemImage: "exclamationmark.triangle")
                                            .scaledFont(.caption).foregroundStyle(Theme.warning)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer()
                                Button("Remove", role: .destructive) {
                                    slack.removeList(list.id)
                                    store.didConnect(.slack)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        HStack {
                            TextField("List link", text: $listLink, prompt: Text("https://…slack.com/lists/…"))
                                .onSubmit { Task { await addList(slack) } }
                            Button("Add") { Task { await addList(slack) } }
                                .disabled(busy || listLink.isEmpty)
                        }
                        if let listMessage {
                            Text(listMessage).scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } header: {
                        Text("Lists")
                    } footer: {
                        Text("In Slack, open a List and choose Copy link. Slack has no way for apps to list your Lists, so add each one here. To-do Lists work best: their Completed and Due date columns map to Rover's.")
                            .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }

                    Section {
                        Toggle("Assign new items to me", isOn: Binding(get: { slack.autoAssignToMe },
                                                                        set: { slack.autoAssignToMe = $0 }))
                    } footer: {
                        Text("When an item shows up unassigned in one of your Lists, made in Rover or added in Slack, Rover assigns it to you in Slack. Items already in a List when you add it aren't changed, and neither are completed ones. This applies to every List here, so turn it off if you add a shared team List.")
                            .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }

                    #if os(macOS)
                    if let shortcut = app.slackShortcut, !slack.lists.isEmpty {
                        SlackShortcutSection(shortcut: shortcut, lists: slack.lists)
                    }
                    #endif
                }
            }
            .formStyle(.grouped)
        } else {
            #if os(macOS)
            SampleSlackSettings()
            #else
            SampleNote()
            #endif
        }
    }

    private func connect(_ slack: SlackConnector) async {
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await slack.connect(token: token)
            token = ""
            store.didConnect(.slack)
        } catch {
            message = SourceError.from(error, source: .slack).localizedDescription
        }
    }

    private func addList(_ slack: SlackConnector) async {
        busy = true
        listMessage = nil
        defer { busy = false }
        do {
            try await slack.addList(listLink)
            listLink = ""
            store.didConnect(.slack)
        } catch {
            listMessage = SourceError.from(error, source: .slack).localizedDescription
        }
    }

    /// The user-token scopes Rover uses, plus the message shortcut (which Slack
    /// requires a bot user and the bot `commands` scope for; Rover never uses the bot token).
    static let manifest = """
    display_information:
      name: Rover
      description: Shows your Slack List items in Rover and saves your changes back to them.
    features:
      bot_user:
        display_name: Rover
        always_online: false
      shortcuts:
        - name: Add to Rover
          type: message
          callback_id: \(SlackSettings.shortcutCallbackID)
          description: Add this message to your Rover Slack List, assigned to you
    oauth_config:
      scopes:
        bot:
          - commands
        user:
          - lists:read
          - lists:write
          - users:read
          - channels:history
          - groups:history
          - im:history
          - mpim:history
    settings:
      interactivity:
        is_enabled: true
      org_deploy_enabled: false
      socket_mode_enabled: true
      token_rotation_enabled: false
    """
}

#if os(macOS)
/// Sets up the "Add to Rover" message shortcut: Socket Mode needs an app-level token.
struct SlackShortcutSection: View {
    @Bindable var shortcut: SlackShortcutListener
    let lists: [SlackListRef]
    @Environment(\.openURL) private var openURL
    @State private var token = ""
    @State private var busy = false
    @State private var message: String?
    @State private var copied = false

    var body: some View {
        Section {
            if shortcut.isSetUp {
                status
                Picker("Adds to", selection: Binding(get: { shortcut.targetList?.id ?? "" }, set: { shortcut.listID = $0 })) {
                    ForEach(lists) { Text($0.title).tag($0.id) }
                }
                if let result = shortcut.lastResult {
                    LabeledContent("Last used") {
                        Text(result).fixedSize(horizontal: false, vertical: true)
                    }
                    .scaledFont(.caption)
                }
                HStack {
                    Spacer()
                    Button("Turn Off Shortcut", role: .destructive) { shortcut.turnOff() }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Adds \u{201C}Add to Rover\u{201D} to every message's More actions menu in Slack. It puts the message in a List, linked back to it and assigned to you.")
                    Text("1. In your Rover Slack app, open App Manifest, replace it with Rover's new manifest, and save.")
                    HStack {
                        Button(copied ? "Copied" : "Copy Manifest") {
                            Clipboard.copy(SlackSettings.manifest)
                            copied = true
                        }
                        Button("Open Slack Apps…") { openURL(URL(string: "https://api.slack.com/apps")!) }
                    }
                    Text("2. Reinstall the app to your workspace when Slack asks.")
                    Text("3. In Basic Information › App-Level Tokens, generate a token with the connections:write scope and paste it here.")
                }
                .scaledFont(.callout)
                .fixedSize(horizontal: false, vertical: true)
                SecureField("App-Level Token", text: $token, prompt: Text("xapp-…"))
                if let message {
                    Text(message).scaledFont(.caption).foregroundStyle(Theme.overdue).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Turn On Shortcut") { Task { await setUp() } }
                        .disabled(busy || token.isEmpty)
                }
            }
        } header: {
            Text("Message shortcut")
        } footer: {
            Text("Works while Rover is open on this Mac: Rover keeps a connection open to Slack instead of using a server. Only you can use it, even though Slack shows it to everyone in the workspace. The token stays in your Keychain.")
                .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var status: some View {
        switch shortcut.state {
        case .ready:
            Label("Ready. In Slack, hover a message, choose More actions (⋯), then Add to Rover.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .connecting:
            Label("Connecting to Slack…", systemImage: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
                .fixedSize(horizontal: false, vertical: true)
        case .off:
            Label("Off", systemImage: "pause.circle").foregroundStyle(.secondary)
        }
    }

    private func setUp() async {
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await shortcut.setUp(appToken: token)
            token = ""
        } catch {
            message = SourceError.from(error, source: .slack).localizedDescription
        }
    }
}
#endif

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
                Text("Jira and Slack don't notify Rover of changes, so Rover checks them on this schedule while it's open, and when you press ⌘R. Reminders updates right away.")
                    .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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

#if os(macOS)
/// The shortcut setup with a made-up List, so it can be seen with -sampleData.
private struct SampleSlackSettings: View {
    @Environment(TaskStore.self) private var store
    @State private var shortcut: SlackShortcutListener?

    var body: some View {
        Form {
            Section { Text("Sample Slack (-sampleData).").scaledFont(.caption).foregroundStyle(.secondary) }
            if let shortcut {
                SlackShortcutSection(shortcut: shortcut, lists: [SlackListRef(id: "F0SAMPLE", title: "Rover Tasks")])
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let defaults = UserDefaults(suiteName: "rover.sample.slack")!
            shortcut = SlackShortcutListener(slack: SlackConnector(defaults: defaults, loadToken: false), store: store, defaults: defaults)
        }
    }
}
#endif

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
