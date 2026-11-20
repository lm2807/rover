// Your Slack tasks, in one Durable Object with its own SQLite database, so every read sees the
// latest write. Each Rover that's open keeps a WebSocket here and hears "changed" when anything
// does, then fetches the tasks again. The sockets hibernate between messages, and "ping" is
// answered with "pong" without waking the object.
//
// It also announces tasks as they come due: an alarm wakes it at the next due time, and it pushes
// an alert to each iPhone that registered (PUT /devices), so the alert comes even when Rover on
// the iPhone hasn't run since the task was added or changed.
//
// And it wakes Rover on the iPhone in the background when something changes there (a Slack task
// here, or a reminder or Jira issue the Mac saw: POST /wake), so its badge stays right. iOS
// suspends Rover in the background and nothing else would tell it. See requestWake.
import { DurableObject } from "cloudflare:workers";
import { dueAlert, send, wake as silentPush } from "./apns.js";
import { changedRow, DONE_DAYS, newRow, wire, withAlert } from "./tasks.js";

const COLUMNS = ["id", "title", "text", "link", "author", "channel", "due_day", "due_time", "completed_at", "created_at", "updated_at", "import_key",
  "alert_at", "alerted_at"];
// Not yet announced: when the alarm should next wake up for it.
const WAITING = "completed_at IS NULL AND alert_at IS NOT NULL AND (alerted_at IS NULL OR alerted_at != alert_at)";
// Seconds a wake-up waits, so a burst of changes wakes the iPhone once (Apple holds back silent
// pushes sent too often), and iCloud has a moment to bring a reminder changed on the Mac.
const WAKE_DELAY = 30;

export class SlackTasks extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec(`CREATE TABLE IF NOT EXISTS tasks (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      text TEXT,
      link TEXT,
      author TEXT,
      channel TEXT,
      due_day TEXT,
      due_time REAL,
      completed_at REAL,
      created_at REAL NOT NULL,
      updated_at REAL NOT NULL,
      import_key TEXT UNIQUE
    )`);
    const have = new Set(this.sql.exec("PRAGMA table_info(tasks)").toArray().map((c) => c.name));
    for (const column of ["alert_at", "alerted_at"]) {
      if (!have.has(column)) this.sql.exec(`ALTER TABLE tasks ADD COLUMN ${column} REAL`);
    }
    this.sql.exec(`CREATE TABLE IF NOT EXISTS devices (
      token TEXT PRIMARY KEY,
      environment TEXT NOT NULL,
      platform TEXT NOT NULL,
      updated_at REAL NOT NULL
    )`);
    this.sql.exec("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT)");
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  /** The live connection (GET /live, already checked by the Worker). */
  async fetch(request) {
    if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") return new Response("Expected a WebSocket", { status: 426 });
    const [client, server] = Object.values(new WebSocketPair());
    // The iPhone's socket is open only while Rover is in front, when it needs no waking.
    const platform = new URL(request.url).searchParams.get("platform");
    this.ctx.acceptWebSocket(server, platform === "ios" ? ["ios"] : []);
    // Rover fetches on "hello" too, to catch up on anything it missed while it wasn't connected.
    server.send("hello");
    return new Response(null, { status: 101, webSocket: client });
  }

  webSocketMessage() {}

  webSocketClose(ws, code) {
    try { ws.close(code === 1005 ? 1000 : code, "closing"); } catch {}
  }

  /** Open tasks, and ones completed in the last DONE_DAYS. */
  list() {
    const since = Date.now() / 1000 - DONE_DAYS * 24 * 3600;
    return this.sql.exec("SELECT * FROM tasks WHERE completed_at IS NULL OR completed_at >= ? ORDER BY created_at", since)
      .toArray().map(wire);
  }

  get(id) {
    const row = this.row(id);
    return row ? wire(row) : null;
  }

  count() {
    return this.sql.exec("SELECT COUNT(*) AS n FROM tasks").one().n;
  }

  /** How many devices get pushes, and when the next alert is due (for /check). */
  pushes() {
    const devices = this.sql.exec("SELECT COUNT(*) AS n FROM devices").one().n;
    const next = this.sql.exec(`SELECT MIN(alert_at) AS at FROM tasks WHERE ${WAITING}`).one().at;
    return { devices, next: next ?? null };
  }

  /** Your time zone, from the iPhone: date-only tasks are announced at 9 AM in it. */
  get timeZone() {
    return this.sql.exec("SELECT value FROM settings WHERE key = 'timeZone'").toArray()[0]?.value ?? "UTC";
  }

  /**
   * An iPhone that wants alerts (its APNs token, and "sandbox" or "production"). A new time zone
   * moves date-only tasks' alerts to 9 AM in it.
   */
  async register({ token, environment, platform, timeZone }) {
    if (typeof token !== "string" || !/^[0-9a-f]{32,200}$/i.test(token)) return { error: "That isn't a device token." };
    this.sql.exec("INSERT OR REPLACE INTO devices (token, environment, platform, updated_at) VALUES (?, ?, ?, ?)",
      token, environment === "sandbox" ? "sandbox" : "production", platform === "macos" ? "macos" : "ios", Date.now() / 1000);
    if (typeof timeZone === "string" && timeZone && timeZone !== this.timeZone && validZone(timeZone)) {
      this.sql.exec("INSERT OR REPLACE INTO settings (key, value) VALUES ('timeZone', ?)", timeZone);
      const now = Date.now() / 1000;
      for (const row of this.sql.exec("SELECT * FROM tasks WHERE completed_at IS NULL AND due_day IS NOT NULL AND due_time IS NULL").toArray()) {
        this.write(withAlert(row, row, timeZone, now));
      }
    }
    await this.arm();
    return { ok: true };
  }

  /** When a wake-up is waiting to go (seconds), or null. */
  get wakeAt() {
    const value = this.sql.exec("SELECT value FROM settings WHERE key = 'wakeAt'").toArray()[0]?.value;
    return value == null ? null : Number(value);
  }

  /** Something changed that the iPhone's badge may count: wake it in WAKE_DELAY, unless already due to. */
  requestWake() {
    if (this.wakeAt != null) return;
    this.sql.exec("INSERT OR REPLACE INTO settings (key, value) VALUES ('wakeAt', ?)", String(Date.now() / 1000 + WAKE_DELAY));
  }

  /** POST /wake: the Mac saw a reminder or Jira issue change. */
  async wake() {
    this.requestWake();
    await this.arm();
  }

  /** The waiting wake-up, to every iPhone without Rover open. Never retried: the next change sends another. */
  async sendWake() {
    this.sql.exec("DELETE FROM settings WHERE key = 'wakeAt'");
    if (!this.env.APNS_KEY || !this.env.APNS_KEY_ID) return;
    if (this.ctx.getWebSockets("ios").length) return console.log("wake: skipped, Rover is open on the iPhone");
    for (const device of this.sql.exec("SELECT * FROM devices WHERE platform = 'ios'").toArray()) {
      try {
        const result = await send(this.env, device, silentPush());
        console.log(`wake: ${result}`);
        if (result === "gone") this.sql.exec("DELETE FROM devices WHERE token = ?", device.token);
        else this.sql.exec("UPDATE devices SET environment = ? WHERE token = ?", device.environment, device.token);
      } catch (error) {
        console.log(`wake: ${error.message}`);
      }
    }
  }

  /** Announces every task whose time has come, and sends a waiting wake-up, then sleeps until the next. */
  async alarm() {
    const now = Date.now() / 1000;
    const wakeAt = this.wakeAt;
    if (wakeAt != null && wakeAt <= now + 1) await this.sendWake();
    const due = this.sql.exec(`SELECT * FROM tasks WHERE ${WAITING} AND alert_at <= ?`, now + 1).toArray();
    // Without Apple's key there's no one to tell: mark them announced rather than retrying forever.
    const devices = this.env.APNS_KEY && this.env.APNS_KEY_ID ? this.sql.exec("SELECT * FROM devices").toArray() : [];
    let failure;
    for (const row of due) {
      try {
        for (const device of devices) {
          const result = await send(this.env, device, dueAlert(row.id));
          if (result === "gone") this.sql.exec("DELETE FROM devices WHERE token = ?", device.token);
          else this.sql.exec("UPDATE devices SET environment = ? WHERE token = ?", device.environment, device.token);
        }
        this.sql.exec("UPDATE tasks SET alerted_at = alert_at WHERE id = ?", row.id);
      } catch (error) {
        console.log(`push: ${error.message}`);
        failure = error;
      }
    }
    // Throwing makes Cloudflare try the alarm again shortly, for the ones that didn't go.
    if (failure) throw failure;
    await this.arm();
  }

  /** Wakes the object at the next task's alert time or waiting wake-up, if there is one. */
  async arm() {
    const times = [this.sql.exec(`SELECT MIN(alert_at) AS at FROM tasks WHERE ${WAITING}`).one().at, this.wakeAt].filter((t) => t != null);
    const next = times.length ? Math.min(...times) : null;
    if (next == null) await this.ctx.storage.deleteAlarm();
    else await this.ctx.storage.setAlarm(Math.max(next * 1000, Date.now()));
  }

  /**
   * Adds a task. A message that's already an open task isn't added twice: that task comes back
   * (`existing`), or, given a different due date, moves to it (`moved`).
   * Returns `{ task }`, `{ task, existing }`, `{ task, moved }` or `{ error }`.
   */
  async create(input) {
    const now = Date.now() / 1000;
    let row = newRow(input, crypto.randomUUID(), now);
    if (row.error) return row;
    if (row.link) {
      const open = this.sql.exec("SELECT * FROM tasks WHERE link = ? AND completed_at IS NULL LIMIT 1", row.link).toArray()[0];
      if (open) {
        if (row.due_day && (open.due_day !== row.due_day || open.due_time !== row.due_time)) {
          const moved = await this.update(open.id, { due: { day: row.due_day, time: row.due_time ?? undefined } });
          return moved.task ? { task: moved.task, moved: true } : moved;
        }
        return { task: wire(open), existing: true };
      }
    }
    row = withAlert(row, null, this.timeZone, now);
    this.insert(row);
    this.changed();
    await this.arm();
    return { task: wire(row) };
  }

  /** Applies Rover's change. Returns `{ task }`, `{ error }`, or `{ missing: true }`. */
  async update(id, change) {
    const row = this.row(id);
    if (!row) return { missing: true };
    const now = Date.now() / 1000;
    let next = changedRow(row, change, now);
    if (next.error) return next;
    next = withAlert(next, row, this.timeZone, now);
    this.write(next);
    this.changed();
    await this.arm();
    return { task: wire(next) };
  }

  /**
   * Tasks moved in from elsewhere (the old Reminders list, or the shortcut's old inbox), each with
   * an `importKey`, so two devices moving the same ones adds them once. Returns how many were new.
   */
  async import(inputs) {
    let added = 0;
    const now = Date.now() / 1000;
    for (const input of inputs) {
      if (!input?.importKey) continue;
      const row = newRow(input, crypto.randomUUID(), now);
      if (row.error || this.sql.exec("SELECT 1 FROM tasks WHERE import_key = ?", row.import_key).toArray().length) continue;
      this.insert(withAlert(row, null, this.timeZone, now));
      added += 1;
    }
    if (added) {
      this.changed();
      await this.arm();
    }
    return { added };
  }

  row(id) {
    return this.sql.exec("SELECT * FROM tasks WHERE id = ?", id).toArray()[0];
  }

  write(row) {
    this.sql.exec(`UPDATE tasks SET ${COLUMNS.slice(1).map((c) => `${c} = ?`).join(", ")} WHERE id = ?`,
      ...COLUMNS.slice(1).map((c) => row[c] ?? null), row.id);
  }

  insert(row) {
    this.sql.exec(`INSERT INTO tasks (${COLUMNS.join(", ")}) VALUES (${COLUMNS.map(() => "?").join(", ")})`, ...COLUMNS.map((c) => row[c] ?? null));
  }

  /** Tells every open Rover to fetch again, and wakes the iPhone if Rover isn't open there (arm() sends it). */
  changed() {
    this.requestWake();
    for (const ws of this.ctx.getWebSockets()) {
      try { ws.send("changed"); } catch {}
    }
  }
}

function validZone(timeZone) {
  try {
    new Intl.DateTimeFormat("en-US", { timeZone });
    return true;
  } catch {
    return false;
  }
}
