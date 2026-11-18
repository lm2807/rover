// Your Slack tasks, in one Durable Object with its own SQLite database, so every read sees the
// latest write. Each Rover that's open keeps a WebSocket here and hears "changed" when anything
// does, then fetches the tasks again. The sockets hibernate between messages, and "ping" is
// answered with "pong" without waking the object.
import { DurableObject } from "cloudflare:workers";
import { changedRow, DONE_DAYS, newRow, wire } from "./tasks.js";

const COLUMNS = ["id", "title", "text", "link", "author", "channel", "due_day", "due_time", "completed_at", "created_at", "updated_at", "import_key"];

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
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  /** The live connection (GET /live, already checked by the Worker). */
  async fetch(request) {
    if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") return new Response("Expected a WebSocket", { status: 426 });
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server);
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

  /**
   * Adds a task. A message that's already an open task isn't added twice: that task comes back.
   * Returns `{ task }` or `{ error }`.
   */
  create(input) {
    const row = newRow(input, crypto.randomUUID(), Date.now() / 1000);
    if (row.error) return row;
    if (row.link) {
      const open = this.sql.exec("SELECT * FROM tasks WHERE link = ? AND completed_at IS NULL LIMIT 1", row.link).toArray()[0];
      if (open) return { task: wire(open), existing: true };
    }
    this.insert(row);
    this.changed();
    return { task: wire(row) };
  }

  /** Applies Rover's change. Returns `{ task }`, `{ error }`, or `{ missing: true }`. */
  update(id, change) {
    const row = this.row(id);
    if (!row) return { missing: true };
    const next = changedRow(row, change, Date.now() / 1000);
    if (next.error) return next;
    this.sql.exec(`UPDATE tasks SET ${COLUMNS.slice(1).map((c) => `${c} = ?`).join(", ")} WHERE id = ?`,
      ...COLUMNS.slice(1).map((c) => next[c]), id);
    this.changed();
    return { task: wire(next) };
  }

  /**
   * Tasks moved in from elsewhere (the old Reminders list, or the shortcut's old inbox), each with
   * an `importKey`, so two devices moving the same ones adds them once. Returns how many were new.
   */
  import(inputs) {
    let added = 0;
    const now = Date.now() / 1000;
    for (const input of inputs) {
      if (!input?.importKey) continue;
      const row = newRow(input, crypto.randomUUID(), now);
      if (row.error || this.sql.exec("SELECT 1 FROM tasks WHERE import_key = ?", row.import_key).toArray().length) continue;
      this.insert(row);
      added += 1;
    }
    if (added) this.changed();
    return { added };
  }

  row(id) {
    return this.sql.exec("SELECT * FROM tasks WHERE id = ?", id).toArray()[0];
  }

  insert(row) {
    this.sql.exec(`INSERT INTO tasks (${COLUMNS.join(", ")}) VALUES (${COLUMNS.map(() => "?").join(", ")})`, ...COLUMNS.map((c) => row[c]));
  }

  /** Tells every open Rover to fetch again. */
  changed() {
    for (const ws of this.ctx.getWebSockets()) {
      try { ws.send("changed"); } catch {}
    }
  }
}
