# Rover

*Your tasks, wherever they live.*

Rover is a personal task list for macOS and iPhone that gathers actionable items from **Jira**, **Slack** and **Apple Reminders**. Each service stays the source of truth: when you complete, edit or create a task in Rover, Rover saves it in that service, and only shows it as saved once the service confirms.

The main window is a narrow portrait panel. Widen it past 720 pt (or choose View › Horizontal Layout, ⌥⌘2) for a sidebar + list + detail layout with the same tasks and actions. Window › Keep on Top (⌥⌘T) floats it above other windows. In the horizontal layout, the toolbar's sidebar button (or View › Hide Sidebar, ⌃⌘S) hides the sidebar; its view and source choices then move into the list header.

**Text size:** View › Bigger Text (⌘=), Smaller Text (⌘−), Default Text Size (⌘0), or the slider in Settings › General: 85%–175%, default 115%. macOS doesn't apply Dynamic Type to apps, so every font goes through `scaledFont` (`Rover/Theme/TextScale.swift`); the sidebar and detail pane widen with it, and the horizontal layout needs a correspondingly wider window.

## Decisions (2026-11-05)

| Question from the spec | Decision |
|---|---|
| What counts as a Slack task? | ~~Slack List items only.~~ Since 2026-11-10: **a message kept by Rover**, linked back to the message. Kept as reminders until 2026-11-17, now in the `rover-slack` Worker. See [Slack](#slack) below. |
| Mac panel behavior | A normal resizable window (default 380×860) with an optional Keep on Top. Size is remembered per layout. |
| iOS | **Mac first, then iPhone (2026-11-09).** One app target for both; connections sync through iCloud. See [iPhone](#iphone). |
| Backend / sync | **Local only**, with one exception: Slack tasks live in the `rover-slack` Worker (2026-11-17). Each device reads Jira and Reminders directly; connection settings and tokens sync through iCloud. |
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
**Slack tasks.** A Slack task is a Slack message you want to act on, kept by Rover and linked back to the message. Nothing changes in Slack. Each one keeps the message's text, who wrote it and where, and the link. Completing, editing or setting a due date saves it in the Worker.

**Where they live (since 2026-11-17): the `rover-slack` Worker.** From 11-10 to 11-17 they were reminders in a Reminders list named "Slack", synced through iCloud, but a change could take hours to reach the other device. Now the Worker keeps them in one **Durable Object, `SlackTasks`**, with its own SQLite database (`worker/src/store.js`), so every read sees the latest write. Rover reads and changes them over HTTPS, and while it's open (on iPhone: in front) it keeps a **WebSocket** (`/live`) to the Worker. The Worker says `changed` on it whenever any task changes, and `hello` on connecting; both make Rover fetch its Slack tasks again (a change announced during a fetch makes one more fetch), so a change shows on the other device within a second or so. The sockets hibernate between messages, and Rover's `ping` every 30 seconds is answered with `pong` without waking the object. A lost connection is retried, waiting 2 seconds and then longer, up to a minute.
- **Due alerts on the iPhone, pushed (2026-11-18):** Rover's own due alerts are scheduled by the app on each device, so a task added or changed on the Mac never alerted on an iPhone where Rover hadn't run since. So for Slack tasks the Worker alerts instead. The iPhone app registers its push token and time zone (`PUT /devices`, at launch); the Durable Object keeps each task's alert time (its due time, or 9 AM in that time zone for date-only tasks, as `DuePlan` does) and sets an **alarm** for the next one. At that time it pushes "A Slack task is due" through APNs with the task's ID, identified as `due.slack:<id>` like the app's own alerts (so completing it removes it, and tapping opens it). Apple sees only that; the **notification extension** (`RoverNotifications/`) fetches the task from the Worker and shows its title and channel. A time already past when it's set isn't announced, and a changed time is announced again. Once registered, the iPhone app marks Slack tasks as alerting by themselves (`alertsItself`), so they don't alert twice; the Mac still alerts on its own. The APNs key is the team's (`AuthKey_CM52TUZ829.p8`, shared with Apollo: one key serves every app in a team), put in the Worker with Apollo's `worker/scripts/push-apns-key.py` run from `worker/`; `GET /check` shows whether it's set, how many devices registered and the next alert time.
- **Moving from Reminders:** on its first refresh, Rover on each device (the app, not Siri, the widget or the share sheet) moves the "Slack" list's open reminders and those completed in the last 14 days to the Worker (`POST /tasks/import`), then deletes the list (`SlackReminderImport`). Each is keyed by the reminder's iCloud identifier, which is the same on both devices, so moving them twice adds each once. It needs Reminders access, but doesn't ask for it just for this.
- **API** (`worker/src/index.js`): `GET /tasks` (open, plus completed in the last 14 days), `POST /tasks`, `GET`/`PATCH /tasks/<id>` (title, due, completed), `POST /tasks/import`, `GET /live`. Adding a message that's already an open task returns that task. Rover proves itself with `X-Rover-Key`: SHA-256 of `rover-inbox:` + the Slack token, which both sides already hold, so there's no other secret (the prefix is from when it only guarded the shortcut's inbox).

This replaced Slack Lists (2026-11-05 to 11-10). Adding a message to a List only copied part of its text into an item and didn't link back the way Slack's "Later" does (which has no public API), so the user chose Rover-kept tasks instead. Items in the old "Rover Tasks" List were left in Slack, not imported.

- **Adding one:**
  - **"Add to Rover"** message shortcut, in Slack on the Mac or iPhone (⋯ › Add to Rover; it may be under More message shortcuts…). See below.
  - **A Rover reacji** (2026-11-18), the quickest: react to the message with `:rover:` (no due date), `:rover-1h:`, `:rover-3h:`, `:rover-tomorrow:` (9 AM) or `:rover-monday:` (9 AM next Monday; tomorrow on a Sunday), in your Slack time zone. The images are in `worker/emoji/` (redraw them with `swift emoji/make.swift` from `worker/`); add them as custom emoji with those names. Slack sends your reactions to the Worker (Event Subscriptions, user event `reaction_added`, at `/slack/events`); it ignores other emoji and other people's, takes the reacji straight off again (`reactions.remove` as you), so others barely see it, and saves the message like the shortcut does, with no window. A message that's already an open task isn't added again: a reacji with a different due date moves it (so a reacji snoozes too; the shortcut does the same), and either way Slack shows you a note only you see (`chat.postEphemeral`, in the thread for a reply), as it does when saving fails. If even that note can't be posted, the reacji goes back on and stays; a reacji Rover put back is left alone for 10 minutes so it doesn't go round again. A completed task doesn't count: reacting again adds a new one. Whether removing it also clears the message author's Activity notice wasn't known when this was built.
  - **New Task › Slack**, with a message link (Copy link in Slack): Rover reads the message's text and author with the Slack token, suggests a title from its first line, and keeps the text as the task's notes.
  - **Share sheet** on iPhone, Siri and Tinycast work the same way (Slack has one target, "Slack").
- **Access:** Slack tasks need only the Slack token (Reminders access isn't needed since 2026-11-17). The Reminders source still leaves out a list named "Slack".
- **The token** (`users:read` and `channels`/`groups`/`im`/`mpim:history`, kept in iCloud Keychain): reads a linked message's text and author, and proves to the Worker that Rover is yours (below). The manifest in Settings › Slack sets these scopes plus the shortcut, and since 2026-11-18 `channels:read`/`groups:read` (a reacted message's channel name), `reactions:read`/`reactions:write` (the reacji), `chat:write` (its notes only you see) and the reaction event subscription. Reinstalling the app with new scopes gives a new user token: put it in the Worker and in Rover (Settings › Slack › Use a New Token…), since the two must match.
- **Enterprise Grid:** the manifest is org-ready (`org_deploy_enabled: true`). Install the app to the **organization** and add it to each workspace: a workspace-only install offers the shortcut only in that workspace's channels.
- **"Add to Rover" message shortcut** (Settings › Slack › Message shortcut) is answered by a **Cloudflare Worker, `rover-slack`** (`worker/`, `https://rover-slack.danberman.workers.dev`), so it works any time, even with every Rover closed. The Worker checks Slack's signature, acts only when the person using it is the token's owner (the shortcut shows for everyone in the org), then opens a **window in Slack** (`views.open`) to confirm the title and pick a due date: No due date, In 1 hour, In 3 hours (both counted from pressing Add, to the minute), Tomorrow 9 AM, Next Monday 9 AM (not on Sundays, when that's tomorrow), or any date and time, all in your Slack time zone (`users.info` › `tz`). The message waits as `draft:<id>` (1 hour) while the window is open, since Slack's trigger for it lasts only 3 seconds; Cancel adds nothing. On Add, the Worker gets the message's permalink (or builds it from `auth.test`'s workspace URL) and author, and saves it as a Slack task with the due date, which tells every open Rover at once. A reply only you see confirms it. If the window can't open, the message is added without a due date and the reply says why. Until 2026-11-17 it kept messages in a KV inbox (`msg:<id>`) for Rover to collect on refresh. All of them moved into the tasks, and since 2026-11-18 `GET /tasks` no longer checks there (listing it on every refresh used ~40% of KV's free 1,000 lists a day). This is the one exception to "local only": the Worker holds the signing secret and token as secrets, and keeps your Slack tasks.
  - Setup: `cd worker && npm install`, `npx wrangler kv namespace create INBOX` (its id goes in `wrangler.toml`; it holds the window's drafts), `npm run deploy` (it creates the `SlackTasks` Durable Object from `wrangler.toml`'s migration), then `npx wrangler secret put SLACK_SIGNING_SECRET` (Slack app › Basic Information › Signing Secret) and `npx wrangler secret put SLACK_USER_TOKEN` (OAuth & Permissions › User OAuth Token, the same one Rover has). `GET /check` says whether the token works and the drafts and tasks are reachable. `npm test` checks the title, link, signature, key and task logic.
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
- **Identity:** each task is `source + the source's stable ID` (Jira issue ID, the Worker's ID for Slack tasks, reminder identifier), so refetching updates rows instead of duplicating them.
- **Refresh:** on launch; every 5 min while open (5/15/30/manual in Settings); when Rover comes back to the front after ≥1 min; on ⌘R. Jira doesn't push changes, so its edits appear on the next refresh. Reminders and Slack tasks update immediately (Slack's through the Worker's live connection).
- **Writes:** every change is stored as a *pending write* (on disk too) and shown as "Saving to Jira…". Before writing, Rover re-reads the item from the source:
  - If the source changed **the same field** since your edit, Rover shows a **conflict** (Keep Mine / Use Jira's) and overwrites nothing.
  - If the source changed other fields, those are kept and your change is applied.
  - On failure the change stays, with the source's message plus **Retry** and **Discard**. Offline or rate-limited writes wait and retry automatically.
  - A completion isn't drawn as done (filled check, strikethrough) until the source confirms it.
- **Credentials expiring or revoked:** the source shows "needs reconnecting", and unsaved changes stay until you reconnect or discard them.
- **Disconnect** forgets that source's token, cached items and unsaved changes (the confirmation says how many). Nothing changes in the source.
- Items done in the last 14 days show in Completed. Due dates are only shown when the source has them. Rover never makes them up.

## Due dates: badge and notifications
- **Overdue badge:** the Dock icon (Mac) and app icon (iPhone) show how many open tasks are overdue. A task with a due time is overdue once that time passes; one with only a date, from the next day. The list's Overdue section, the due labels and the widget use the same rule (`Due.isOverdue`). The badge updates as tasks change and at each moment a task becomes overdue. On iPhone, Rover also schedules silent badge-only notifications for the next 14 of those moments, so the badge keeps moving while Rover isn't running.
- **Woken to keep the iPhone's badge right (2026-11-19):** iOS suspends Rover in the background, and it can't hear about a change made elsewhere (Reminders has no background notice), so the badge and those scheduled counts went stale until Rover was opened. Now the Worker sends a **silent push** (`content-available`, APNs push type `background`) that wakes Rover for a few seconds; it fetches every source and resets the badge and scheduled counts (`AppModel.catchUp`, `PushDelegate`). The Worker sends one when a Slack task changes, and when Rover on the Mac sees an open reminder or Jira issue appear, finish or change due date (`POST /wake`). Wake-ups wait 30 seconds, so a burst becomes one push (and iCloud has a moment to bring a reminder changed on the Mac), and they're skipped while Rover is open on the iPhone (its live socket says `platform=ios`). **Background refresh** (`<bundle id>.refresh`, asked for every 30 minutes or so; iOS decides) covers what neither sees, such as a Jira issue changed while the Mac sleeps. Neither reaches a Rover swiped away in the app switcher, and iOS limits how many silent pushes it delivers. `wrangler tail rover-slack` shows `wake: sent` or `wake: skipped …`.
- **Due notifications:** a task with a due time notifies at that time; one with only a date notifies at 9 AM on that day. Tasks already past due when Rover learns about them don't notify. Reminders that have their own alarm are left to Reminders, so they don't alert twice. Clicking a notification opens the task. Completing a task removes its delivered notification.
- Both are scheduled on each device (local only, apart from the wake-ups above and the Slack due alerts), so with Rover on the Mac and iPhone a due task notifies on both. iOS keeps at most 64 scheduled notifications per app: Rover schedules the soonest 50 due alerts plus the badge updates. Settings › General (Mac) or Settings (iPhone) › Notifications turns either off. Sample data never schedules notifications, since it shares the bundle ID with the real app. The planning is `DuePlan`, the scheduling is `DueNotifier` (`Rover/App/DueNotifier.swift`).

## Privacy
- Tokens live in the login Keychain (this Mac only) and are never logged.
- The local copy (`~/Library/Containers/com.danberman.rover/Data/Library/Application Support/Rover/tasks.json`) holds the fields needed to show and sync tasks, plus pending writes.
- The app is sandboxed and talks only to your Jira site, `slack.com` and the `rover-slack` Worker (your Cloudflare account), plus Tinycast on this Mac through the loopback-only endpoint above. The Worker is the only Rover backend, and it keeps only your Slack tasks.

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
- Slack tasks: moved to the Worker on 2026-11-17 and checked live then (the move, the iPhone fetching, a new task reaching an open Rover). Still worth watching: the iPhone reconnecting after long sleeps, and the shortcut's reply on the first message added after the move.
- Jira: transitions and create flows on your real projects' workflows.
- Reminders: the `x-apple-reminderkit://` deep link that opens a specific reminder isn't a documented URL scheme.

Next: iOS/iPad companion (same model and connectors, native layout).

## License and contributions

Rover is a personal project, shared as-is under the [MIT License](LICENSE). Fork it and make it your own; I'm not taking issues or pull requests.
