# Rover

*Your tasks, wherever they live.*

Rover is a personal task list for macOS and iPhone that gathers actionable items from **Jira**, **Slack** and **Apple Reminders**. Each service stays the source of truth: when you complete, edit or create a task in Rover, Rover saves it in that service, and only shows it as saved once the service confirms.

The main window is a narrow portrait panel. Widen it past 720 pt (or choose View › Horizontal Layout, ⌥⌘2) for a sidebar + list + detail layout with the same tasks and actions. Window › Keep on Top (⌥⌘T) floats it above other windows. In the horizontal layout, the toolbar's sidebar button (or View › Hide Sidebar, ⌃⌘S) hides the sidebar; its view and source choices then move into the list header.

**Text size:** View › Bigger Text (⌘=), Smaller Text (⌘−), Default Text Size (⌘0), or the slider in Settings › General: 85%–175%, default 115%. macOS doesn't apply Dynamic Type to apps, so every font goes through `scaledFont` (`Rover/Theme/TextScale.swift`); the sidebar and detail pane widen with it, and the horizontal layout needs a correspondingly wider window.

## Decisions (2026-11-05)

| Question from the spec | Decision |
|---|---|
| What counts as a Slack task? | ~~Slack List items only.~~ Since 2026-11-10: **a message kept by Rover** as a reminder in a "Slack" Reminders list, linked back to the message. See [Slack](#slack) below. |
| Mac panel behavior | A normal resizable window (default 380×860) with an optional Keep on Top. Size is remembered per layout. |
| iOS | **Mac first, then iPhone (2026-11-09).** One app target for both; connections sync through iCloud. See [iPhone](#iphone). |
| Backend / sync | **Local only.** No Rover server. Each device reads the sources directly; only connection settings and tokens sync, through iCloud. |
| Jira | **Jira Cloud** (`*.atlassian.net`), email + API token. |

## Sources

### Jira
- Connect in Settings › Jira with your site, email and an **API token without scopes** ([create one](https://id.atlassian.com/manage-profile/security/api-tokens)). Rover checks it against `/rest/api/3/myself` before saving it to the Keychain. (Atlassian's Cloud OAuth still needs a client secret, which a desktop app can't keep, so Rover doesn't use it.)
- **Which issues:** a JQL filter (default `assignee = currentUser()`). Rover wraps it in `(filter) AND (statusCategory != Done OR statusCategoryChangedDate >= -14d)` and uses `POST /rest/api/3/search/jql`.
- **Complete / reopen** never assumes a workflow. Rover reads `GET /issue/{id}/transitions?expand=transitions.fields` and uses transitions into (or out of) the *Done* status category:
  - one transition: it's used;
  - several, or a required Resolution: you pick (each resolution is a separate choice);
  - other required fields, or no such transition: Rover says why and offers Open in Jira.
- **Edit** checks `editmeta` and disables Summary or Due date when the issue's edit screen doesn't have them.
- **Create** lists projects you can create in, then their issue types, and checks `createmeta`. It refuses (with the field names) when the type needs fields Rover can't fill. It assigns the issue to you when the assignee field is available, so it matches the default filter.

- **Comments** (expanded issues): read with `GET /issue/{id}/comment` (newest 50; internal = `jsdPublic: false` in a `service_desk` project). Adding one: service desk projects use JSM's `POST /servicedeskapi/request/{key}/comment` with `public` true (Reply to Customer) or false (Add Internal Note), which Jira's docs name as the way to set internal; other projects use `POST /issue/{id}/comment` with an ADF body. Comments post immediately, not through the offline queue.
- **Status** (Edit sheet): every transition `GET /issue/{id}/transitions` offers; one that needs a resolution becomes a choice per resolution, one that needs other fields is listed as not available here.

### Slack
**Slack tasks (since 2026-11-10).** A Slack task is a Slack message you want to act on, kept by Rover as a reminder in a Reminders list named **"Slack"**, so it syncs between the Mac and iPhone through iCloud like any reminder. Nothing changes in Slack. Each one keeps the message's text, who wrote it and where, and a link back to the message (`reminder.url`, and the last line of the notes, so it reads well in the Reminders app too). Completing, editing or setting a due date saves to that reminder.

This replaced Slack Lists (2026-11-05 to 11-10). Adding a message to a List only copied part of its text into an item and didn't link back the way Slack's "Later" does (which has no public API), so the user chose Rover-kept tasks instead. Items in the old "Rover Tasks" List were left in Slack, not imported.

- **Adding one:**
  - **"Add to Rover"** message shortcut, in Slack on the Mac or iPhone (⋯ › Add to Rover; it may be under More message shortcuts…). See below.
  - **New Task › Slack**, with a message link (Copy link in Slack): Rover reads the message's text and author with the Slack token, suggests a title from its first line, and keeps the text as the task's notes.
  - **Share sheet** on iPhone, Siri and Tinycast work the same way (Slack has one target, "Slack").
- **Where they live:** the "Slack" list in the account new reminders go to (iCloud, usually), made the first time it's needed. Rover finds it by name, since EventKit list IDs differ per device. The Reminders source leaves that list out. Notes Rover writes look like: message text, a blank line, `From Jane Doe in #platform`, then the link; Rover reads the channel and link back out (`SlackNote`).
- **Access:** Slack tasks need Reminders access (Settings › Slack asks), plus the Slack token.
- **The token** (`users:read` and `channels`/`groups`/`im`/`mpim:history`, kept in iCloud Keychain): reads a linked message's text and author, and proves to the Worker that Rover is yours (below). The manifest in Settings › Slack sets these scopes plus the shortcut.
- **Enterprise Grid:** the manifest is org-ready (`org_deploy_enabled: true`). Install the app to the **organization** and add it to each workspace: a workspace-only install offers the shortcut only in that workspace's channels.
- **"Add to Rover" message shortcut** (Settings › Slack › Message shortcut) is answered by a **Cloudflare Worker, `rover-slack`** (`worker/`, `https://rover-slack.danberman.workers.dev`), so it works any time, even with every Rover closed. The Worker checks Slack's signature, acts only when the person using it is the token's owner (the shortcut shows for everyone in the org), then opens a **window in Slack** (`views.open`) to confirm the title and pick a due date: No due date, In 1 hour, In 3 hours (both counted from pressing Add, to the minute), Tomorrow 9 AM, Next Monday 9 AM (not on Sundays, when that's tomorrow), or any date and time, all in your Slack time zone (`users.info` › `tz`). The message waits as `draft:<id>` (1 hour) while the window is open, since Slack's trigger for it lasts only 3 seconds; Cancel adds nothing. On Add, the Worker gets the message's permalink (or builds it from `auth.test`'s workspace URL) and author, and keeps it in its **inbox** (Workers KV `INBOX`, at most 30 days) with the due date. A reply only you see confirms it. If the window can't open, the message is added without a due date and the reply says why. On each refresh, Rover on the Mac or iPhone (or the iPhone widget) collects the inbox (`GET /inbox`), saves each message as a Slack task unless one with the same link exists, and tells the Worker (`POST /inbox/done`). Rover proves itself with `X-Rover-Inbox`: SHA-256 of `rover-inbox:` + the Slack token, which both sides already hold, so there's no other secret. This is the one exception to "local only": the Worker holds the signing secret and token as secrets, and briefly holds messages you add.
  - Setup: `cd worker && npm install`, `npx wrangler kv namespace create INBOX` (its id goes in `wrangler.toml`), `npm run deploy`, then `npx wrangler secret put SLACK_SIGNING_SECRET` (Slack app › Basic Information › Signing Secret) and `npx wrangler secret put SLACK_USER_TOKEN` (OAuth & Permissions › User OAuth Token, the same one Rover has). `GET /check` says whether the token works and the inbox is reachable. `npm test` checks the title, link, signature and inbox-key logic.
  - Before 2026-11-09 the Mac answered the shortcut over Socket Mode, which only worked while Rover was open there.

### Apple Reminders
- Connect asks macOS for Reminders access. macOS only offers full access for reminders. Lists can be hidden in Settings, and read-only lists can't be changed from Rover.
- Changes made in Reminders appear right away (EventKit change notifications).
- Disconnect stops Rover reading Reminders. The macOS permission stays until you turn it off in System Settings › Privacy & Security › Reminders (Settings links there).

## iPhone

The same app target builds for the iPhone (`scripts/sim.sh -sampleData` runs it in the simulator, `scripts/install-iphone.sh` installs it on the phone). Shell files for one platform are filtered in `project.yml`; the iPhone's are in `Rover/iOS/`.

- **Connections sync through iCloud.** Tokens are in iCloud Keychain in the shared access group `…rover.shared` (`Keychain`; the Mac's old login-Keychain items are copied over and then removed). Connection settings, the last-used projects and Quick Add sync through iCloud key-value storage (`CloudSettings`): iCloud's copy wins when both have one, and Disconnect removes it everywhere. Reminders doesn't sync: each device uses its own lists.
- **Layout:** a native list (swipe right to complete, left to edit; pull to refresh; search), a screen per task with the Mac's detail view, the New Task and Edit sheets in an iPhone layout, and Settings with the same connection pages. Text follows Dynamic Type.
- **Due Today widget** (`RoverWidget/`): overdue and due-today tasks on the Home and Lock Screens. It shows the newer of the app's copy and its own fetch (every 30 minutes and just after midnight), and keeps its own file (`widget.json`) so it never writes over the app's unsaved changes. The circle completes a task the way the app does; when Jira wants a choice, it says so and tapping the task opens Rover (`rover://task/<source>/<id>`).
- **Share sheet** (`RoverShare/`): shared text or a link becomes a task. The link goes into the Jira description, the reminder's URL, or a Slack task (a Slack message link becomes its message link).
- **Siri:** "Add a task in Rover" (also "Add a Rover task", "New Rover task", "Add a Jira task in Rover"…). Siri asks what the task is and adds it where **Settings › Quick Add** points (Jira's IT project unless changed), then says the new key. It's an App Intent (`AddTaskIntent`), so it's in Shortcuts on the Mac too.
- **Not on iPhone:** the Tinycast endpoint. (Slack's Add to Rover works from the Slack iPhone app through the Worker.)
- The extensions compile the app's `Model`, `Sources` and `Sync` folders in (no framework); `TaskCreator` is the one create path for Tinycast, Siri and the share sheet.

## Adding tasks from Tinycast

**Add Rover Task** is a Tinycast extension (source in `TinycastExtension/`). In Tinycast, type a task and press **Tab**: a form opens with the text as its title, **Service** set to Jira and **Project** set to Information Technology (IT). Any dropdowns the project takes appear below it (IT's **Effort (IT)**, 💪 to 💪💪💪💪💪, optional and blank by default); ⌘↵ adds it. Slack and Apple Reminders show a List picker instead (Slack's only list is "Slack").

- **How it reaches Rover:** while Rover is open it listens on `127.0.0.1:51735` (loopback only, `Rover/Sync/TaskInbox.swift`). `GET /v1/targets` lists each connected service's projects or lists; `GET /v1/form?source=&target=` lists that target's dropdowns; `POST /v1/tasks` with `{"source", "target", "title", "choices": {field: option}}` creates the task through the same path as New Task (remembered or "Task" issue type, refusing a missing required dropdown or when the type needs fields Rover can't fill) and answers only once the service has confirmed it.
- **Who may call it:** requests need an `X-Rover-Client` header, no `Origin` and a `Host` of `127.0.0.1` or `localhost` on that port. A web page can't send that header without a preflight Rover never answers, so websites can't create tasks. The extension never sees a Jira or Slack token.
- **Rover closed:** the form says so and offers Open Rover. The first call makes macOS ask whether Tinycast may find devices on local networks; it must be allowed.
- **Build and install:** `cd TinycastExtension && npm install && npm run build`, then in Tinycast choose Settings › Extensions › Add from folder › `dist` (or copy `dist/` to `~/Library/Application Support/com.tinycast.app.custom/extensions/rover/`). `-apiPort 51736` serves the endpoint from a sample-data build too.

## Sync behavior
- **Identity:** each task is `source + the source's stable ID` (Jira issue ID, reminder identifier for Slack tasks and reminders), so refetching updates rows instead of duplicating them.
- **Refresh:** on launch; every 5 min while open (5/15/30/manual in Settings); when Rover comes back to the front after ≥1 min; on ⌘R. Jira doesn't push changes, so its edits appear on the next refresh, which is also when Rover collects messages from Slack's shortcut. Reminders and Slack tasks update immediately.
- **Writes:** every change is stored as a *pending write* (on disk too) and shown as "Saving to Jira…". Before writing, Rover re-reads the item from the source:
  - If the source changed **the same field** since your edit, Rover shows a **conflict** (Keep Mine / Use Jira's) and overwrites nothing.
  - If the source changed other fields, those are kept and your change is applied.
  - On failure the change stays, with the source's message plus **Retry** and **Discard**. Offline or rate-limited writes wait and retry automatically.
  - A completion isn't drawn as done (filled check, strikethrough) until the source confirms it.
- **Credentials expiring or revoked:** the source shows "needs reconnecting", and unsaved changes stay until you reconnect or discard them.
- **Disconnect** forgets that source's token, cached items and unsaved changes (the confirmation says how many). Nothing changes in the source.
- Items done in the last 14 days show in Completed. Due dates are only shown when the source has them. Rover never makes them up.

## Due dates: badge and notifications
- **Overdue badge:** the Dock icon (Mac) and app icon (iPhone) show how many open tasks are overdue. A task with a due time is overdue once that time passes; one with only a date, from the next day. The list's Overdue section, the due labels and the widget use the same rule (`Due.isOverdue`). The badge updates as tasks change and at each moment a task becomes overdue. On iPhone, Rover also schedules silent badge-only notifications for the next 14 of those moments, so the badge keeps moving while Rover isn't running; a task completed elsewhere is only noticed the next time Rover syncs.
- **Due notifications:** a task with a due time notifies at that time; one with only a date notifies at 9 AM on that day. Tasks already past due when Rover learns about them don't notify. Reminders that have their own alarm are left to Reminders, so they don't alert twice. Clicking a notification opens the task. Completing a task removes its delivered notification.
- Both are scheduled on each device (local only, no push), so with Rover on the Mac and iPhone a due task notifies on both. iOS keeps at most 64 scheduled notifications per app: Rover schedules the soonest 50 due alerts plus the badge updates. Settings › General (Mac) or Settings (iPhone) › Notifications turns either off. Sample data never schedules notifications, since it shares the bundle ID with the real app. The planning is `DuePlan`, the scheduling is `DueNotifier` (`Rover/App/DueNotifier.swift`).

## Privacy
- Tokens live in the login Keychain (this Mac only) and are never logged.
- The local copy (`~/Library/Containers/com.danberman.rover/Data/Library/Application Support/Rover/tasks.json`) holds the fields needed to show and sync tasks, plus pending writes.
- The app is sandboxed and talks only to your Jira site and `slack.com`, plus Tinycast on this Mac through the loopback-only endpoint above. There's no Rover backend.

## Build and run

Requires Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
scripts/install.sh                 # build (Release), install in /Applications and open it
scripts/dev.sh                     # build (Debug) and run with your real sources
scripts/dev.sh -sampleData         # made-up tasks; nothing is saved or sent
scripts/dev.sh -sampleData -sampleStates -select runbook -wide
scripts/shot.sh build/shots/x      # screenshot Rover's windows
xcodebuild -project Rover.xcodeproj -scheme Rover -destination 'platform=macOS,arch=arm64' test
```

Launch options are documented in `Rover/App/LaunchOptions.swift`. The app icon is `Rover/Resources/AppIcon.icon` (art in `Assets/rover.png`); the same art, rounded, is the `RoverMark` image on the welcome screen. To build under your own team, copy `Local.example.xcconfig` to `Local.xcconfig`.

### Layout
```
Rover/Model      TaskItem, TaskChange, Due/CalendarDay, capabilities
Rover/Sources    SourceConnector protocol + Jira/, Slack/, Reminders/, Sample/
Rover/Sync       TaskStore (pending writes, conflicts, refresh), TaskQuery (views), Persistence
Rover/Views      portrait panel, horizontal layout, rows, sheets
Rover/Settings   per-source connect / reconnect / disconnect
RoverTests       sync engine, views, Jira/Slack/Reminders mapping
```

## Status

Built and verified with sample data (screenshots of portrait, horizontal, light/dark, sync states, edit/create sheets, settings) and 71 unit tests.

**Not yet exercised against live accounts**, and worth checking on first connect:
- Slack tasks: the shortcut's inbox round trip (Worker → Rover → Reminders), and Reminders showing the link in the notes. Two devices collecting at the same moment could both save a message before either sees the other's; the second refresh doesn't add more.
- Jira: transitions and create flows on your real projects' workflows.
- Reminders: the `x-apple-reminderkit://` deep link that opens a specific reminder isn't a documented URL scheme.

Next: iOS/iPad companion (same model and connectors, native layout).
