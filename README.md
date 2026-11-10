# Rover

*Your tasks, wherever they live.*

Rover is a personal task list for macOS and iPhone that gathers actionable items from **Jira**, **Slack Lists** and **Apple Reminders**. Each service stays the source of truth: when you complete, edit or create a task in Rover, Rover saves it in that service, and only shows it as saved once the service confirms.

The main window is a narrow portrait panel. Widen it past 720 pt (or choose View › Horizontal Layout, ⌥⌘2) for a sidebar + list + detail layout with the same tasks and actions. Window › Keep on Top (⌥⌘T) floats it above other windows. In the horizontal layout, the toolbar's sidebar button (or View › Hide Sidebar, ⌃⌘S) hides the sidebar; its view and source choices then move into the list header.

**Text size:** View › Bigger Text (⌘=), Smaller Text (⌘−), Default Text Size (⌘0), or the slider in Settings › General: 85%–175%, default 115%. macOS doesn't apply Dynamic Type to apps, so every font goes through `scaledFont` (`Rover/Theme/TextScale.swift`); the sidebar and detail pane widen with it, and the horizontal layout needs a correspondingly wider window.

## Decisions (2026-11-05)

| Question from the spec | Decision |
|---|---|
| What counts as a Slack task? | **Slack List items only.** See [Slack](#slack) below. |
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
**Source-of-truth model.** Slack messages are never tasks on their own. Slack's "Later"/To-dos has no public API (only an undocumented web-client endpoint, which Rover doesn't use). Rover works with **Slack Lists** through the public Lists API (`slackLists.items.*`, Sept 2025):

- A **Slack List item is the task**, and Slack is its source of truth. Completing, editing or creating one changes it in the List in Slack.
- To track a message, use New Task › Slack Lists and paste the message link. Rover creates a **List item** in the List you choose and fills its Message (or Link) column with the message link. The message itself doesn't change.
- Rover never keeps app-only "Slack tasks". Everything it shows from Slack is a real List item.

Details:
- Setup: create a Slack app from the manifest in Settings › Slack (user scopes: `lists:read`, `lists:write`, and `channels`/`groups`/`im`/`mpim:history` to read a linked message's text), install it, and paste its **User OAuth Token**.
- **Lists are added by link** (in Slack: open the List › Copy link), because Slack has no API that lists your Lists. Lists need a paid Slack plan.
- Columns: the primary column is the title. *Completed* is a `todo_completed` / `completed` column, or a checkbox named like "Done". *Due* is `todo_due_date` / `due_date`, or a date column named "Due". A List without a completion column is shown, but Rover disables Complete and says why.
- **Open in Slack** opens the List: Slack doesn't document links to single List items.
- **Assignees** (Edit sheet): Jira suggests people from `user/assignable/search` for the issue and saves with `PUT /issue/{id}/assignee`. Slack reads and writes the List's assignee column (`{"user": [ids]}`; clearing with `[]` is unconfirmed) and searches the workspace directory from `users.list`, which needs the `users:read` user scope; without it, assignees show as "Slack member".
- **Assign new items to me** (Settings › Slack, on by default): items created in Rover, and items that appear unassigned in a List Rover has read before, are assigned to you through the normal save path. Rover remembers each List's item IDs (`slack.knownItems`), so adding a List or turning this on never reassigns what's already there; completed items are skipped.
- **"Add to Rover" message shortcut** (Settings › Slack › Message shortcut). On any message, in Slack on the Mac or iPhone, More actions › Add to Rover creates an item in the List: title from the message's first line, Message/Link column set to the message's permalink, and assigned to you if the List has an assignee column. A reply only you see says what happened. **It's answered by a Cloudflare Worker, `rover-slack`** (`worker/`, `https://rover-slack.danberman.workers.dev`), so it works any time, even with every Rover closed. This is the one exception to "local only": the Worker keeps the Slack **signing secret** and **User OAuth Token** as Worker secrets, and acts only when the person using the shortcut is the token's owner (an internal app's shortcut shows for everyone in the workspace). The List is `LIST_ID` in `worker/wrangler.toml`.
  - Setup: `cd worker && npm install && npm run deploy`, then `npx wrangler secret put SLACK_SIGNING_SECRET` (Slack app › Basic Information › Signing Secret) and `npx wrangler secret put SLACK_USER_TOKEN` (OAuth & Permissions › User OAuth Token). Then paste Rover's manifest (Settings › Slack › Copy Manifest) into the Slack app's App Manifest: it points Interactivity at the Worker and turns Socket Mode off. `npm test` checks the ported column, title and signature logic.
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
- **Share sheet** (`RoverShare/`): shared text or a link becomes a task. The link goes into the Jira description, the reminder's URL, or a Slack List's message column (Slack message links only).
- **Siri:** "Add a task in Rover" (also "Add a Rover task", "New Rover task", "Add a Jira task in Rover"…). Siri asks what the task is and adds it where **Settings › Quick Add** points (Jira's IT project unless changed), then says the new key. It's an App Intent (`AddTaskIntent`), so it's in Shortcuts on the Mac too.
- **Not on iPhone:** the Tinycast endpoint. (Slack's Add to Rover works from the Slack iPhone app through the Worker.)
- The extensions compile the app's `Model`, `Sources` and `Sync` folders in (no framework); `TaskCreator` is the one create path for Tinycast, Siri and the share sheet.

## Adding tasks from Tinycast

**Add Rover Task** is a Tinycast extension (source in `TinycastExtension/`). In Tinycast, type a task and press **Tab**: a form opens with the text as its title, **Service** set to Jira and **Project** set to Information Technology (IT). Any dropdowns the project takes appear below it (IT's **Effort (IT)**, 💪 to 💪💪💪💪💪, optional and blank by default); ⌘↵ adds it. Slack Lists and Apple Reminders show a List picker instead.

- **How it reaches Rover:** while Rover is open it listens on `127.0.0.1:51735` (loopback only, `Rover/Sync/TaskInbox.swift`). `GET /v1/targets` lists each connected service's projects or lists; `GET /v1/form?source=&target=` lists that target's dropdowns; `POST /v1/tasks` with `{"source", "target", "title", "choices": {field: option}}` creates the task through the same path as New Task (remembered or "Task" issue type, refusing a missing required dropdown or when the type needs fields Rover can't fill) and answers only once the service has confirmed it.
- **Who may call it:** requests need an `X-Rover-Client` header, no `Origin` and a `Host` of `127.0.0.1` or `localhost` on that port. A web page can't send that header without a preflight Rover never answers, so websites can't create tasks. The extension never sees a Jira or Slack token.
- **Rover closed:** the form says so and offers Open Rover. The first call makes macOS ask whether Tinycast may find devices on local networks; it must be allowed.
- **Build and install:** `cd TinycastExtension && npm install && npm run build`, then in Tinycast choose Settings › Extensions › Add from folder › `dist` (or copy `dist/` to `~/Library/Application Support/com.tinycast.app.custom/extensions/rover/`). `-apiPort 51736` serves the endpoint from a sample-data build too.

## Sync behavior
- **Identity:** each task is `source + the source's stable ID` (Jira issue ID, `listID/rowID`, reminder identifier), so refetching updates rows instead of duplicating them.
- **Refresh:** on launch; every 5 min while open (5/15/30/manual in Settings); when Rover comes back to the front after ≥1 min; on ⌘R. Jira and Slack don't push changes, so their edits appear on the next refresh. Reminders updates immediately.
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

Built and verified with sample data (screenshots of portrait, horizontal, light/dark, sync states, edit/create sheets, settings) and 77 unit tests.

**Not yet exercised against live accounts**, and worth checking on first connect:
- Slack shortcut: filling a to-do List's built-in Assignee column with `{"user": [id]}` (Slack documents that shape for people columns, not for `todo_assignee`). If Slack rejects it, Rover adds the item unassigned and says so. Also unconfirmed: the Socket Mode envelope type for message shortcuts (Rover handles any envelope by its payload type).
- Slack: writing a `todo_completed` cell as `{"checkbox": true}`, and clearing a due date with `"date": []`. Slack documents neither, so if Slack rejects them, Rover shows Slack's error instead of pretending.
- Jira: transitions and create flows on your real projects' workflows.
- Reminders: the `x-apple-reminderkit://` deep link that opens a specific reminder isn't a documented URL scheme.

Next: iOS/iPad companion (same model and connectors, native layout).
