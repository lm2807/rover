// Slack tasks as the Worker keeps them: checking what Rover sends, and the shape Rover reads back.
// Kept apart from the Durable Object (store.js) so the tests can run it under plain Node.
import { zonedDate } from "./slack.js";

// Completed tasks show in Rover for this long, like the other sources.
export const DONE_DAYS = 14;

/** What GET /tasks returns for a row: times are Unix seconds, `due` is the day and the moment. */
export function wire(row) {
  const task = {
    id: row.id,
    title: row.title,
    completed: row.completed_at != null,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
  for (const [key, column] of [["text", "text"], ["link", "link"], ["author", "author"], ["channel", "channel"], ["completedAt", "completed_at"]]) {
    if (row[column] != null) task[key] = row[column];
  }
  if (row.due_day) task.due = row.due_time != null ? { day: row.due_day, time: row.due_time } : { day: row.due_day };
  return task;
}

/** A new row from Rover or the shortcut, or `{ error }`. */
export function newRow(input, id, now) {
  const fields = checked(input ?? {}, { creating: true });
  if (fields.error) return fields;
  const created = number(input.createdAt) ?? now;
  return {
    id,
    title: fields.title,
    text: fields.text ?? null,
    link: fields.link ?? null,
    author: fields.author ?? null,
    channel: fields.channel ?? null,
    due_day: fields.due?.day ?? null,
    due_time: fields.due?.time ?? null,
    completed_at: input.completed === true ? (number(input.completedAt) ?? now) : null,
    created_at: created,
    updated_at: now,
    import_key: typeof input.importKey === "string" && input.importKey ? input.importKey : null,
  };
}

/** `row` with Rover's change applied (title, due, completed), or `{ error }`. */
export function changedRow(row, change, now) {
  const fields = checked(change ?? {}, { creating: false });
  if (fields.error) return fields;
  const next = { ...row, updated_at: now };
  if (fields.title !== undefined) next.title = fields.title;
  if (fields.due !== undefined) {
    next.due_day = fields.due?.day ?? null;
    next.due_time = fields.due?.time ?? null;
  }
  if (change.completed === true) next.completed_at = row.completed_at ?? now;
  if (change.completed === false) next.completed_at = null;
  return next;
}

// Tasks with a date but no time are announced at this hour on their day, as in the app (DuePlan).
export const DATE_ONLY_HOUR = 9;

/** When to announce a task (Unix seconds): its due time, or 9 AM on its day in `tz`. Null when done or undated. */
export function alertAt(row, tz) {
  if (row.completed_at != null || !row.due_day) return null;
  if (row.due_time != null) return row.due_time;
  const [y, m, d] = row.due_day.split("-").map(Number);
  return zonedDate(tz || "UTC", y, m, d, DATE_ONLY_HOUR, 0).getTime() / 1000;
}

/**
 * `row` with when to announce it (`alert_at`) and whether that's done (`alerted_at`, the alert
 * time it was announced for). A time already past when it's set isn't announced, as in the app;
 * a changed time is announced again.
 */
export function withAlert(row, previous, tz, now) {
  const at = alertAt(row, tz);
  const alerted = previous && previous.alert_at === at ? (previous.alerted_at ?? null) : (at != null && at <= now ? at : null);
  return { ...row, alert_at: at, alerted_at: alerted };
}

function checked(input, { creating }) {
  const fields = {};
  if (creating || input.title !== undefined) {
    const title = typeof input.title === "string" ? input.title.trim() : "";
    if (!title) return { error: "A Slack task needs a title." };
    fields.title = title.slice(0, 1000);
  }
  for (const key of ["text", "author", "channel"]) {
    if (typeof input[key] === "string" && input[key].trim()) fields[key] = input[key].trim().slice(0, 40000);
  }
  if (typeof input.link === "string" && input.link) {
    if (!/^https:\/\/[^\s]+$/.test(input.link)) return { error: "A message link has to be an https link." };
    fields.link = input.link;
  }
  if (input.due === null) fields.due = null;
  else if (input.due !== undefined) {
    const day = input.due?.day;
    if (typeof day !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return { error: "A due date needs a day (YYYY-MM-DD)." };
    const time = input.due.time;
    if (time != null && number(time) == null) return { error: "A due time has to be Unix seconds." };
    fields.due = { day, time: number(time) };
  }
  if (input.completed !== undefined && typeof input.completed !== "boolean") return { error: "completed has to be true or false." };
  return fields;
}

function number(value) {
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}
