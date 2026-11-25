// The pieces of Rover's Slack code the shortcut needs, ported from the Swift app
// (SlackText, SlackTaskServer) so both read messages and check Rover's key the same way.

/**
 * Slack's markup (<url|label>, <@U123>, &amp;) as plain text. A mention becomes @ and the person's
 * name from `names` (user ID → name, from `mentioned` and users.info), or @someone.
 */
export function plain(text, names = {}) {
  return text
    .replace(/<([^>]*)>/g, (_, inner) => {
      const [target, label] = inner.split("|", 2);
      if (target.startsWith("@")) return "@" + (names[target.slice(1)] || label?.replace(/^@/, "") || "someone");
      if (label !== undefined) return target.startsWith("#") ? `#${label}` : label;
      if (inner.startsWith("!")) return "@" + inner.slice(1);
      return inner;
    })
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&amp;", "&");
}

/** The people a message mentions (<@U123>), each once. */
export function mentioned(text) {
  return [...new Set([...(text ?? "").matchAll(/<@([A-Z0-9]+)(?:\|[^>]*)?>/g)].map((m) => m[1]))];
}

/** The name Slack shows for someone (users.info's `user`): their display name, else their full name. */
export function shownName(user) {
  return user?.profile?.display_name || user?.profile?.real_name || user?.real_name || user?.name || undefined;
}

/** A short title from a message: its first non-empty line, trimmed. */
export function title(text, limit = 200, names = {}) {
  const line = plain(text ?? "", names).split(/\r?\n/).map((l) => l.trim()).find((l) => l) ?? "";
  return line.length > limit ? line.slice(0, limit - 1).trimEnd() + "…" : line;
}

/**
 * A message link built by hand, when Slack won't give one, from the workspace's address
 * (auth.test's `url`, such as https://acme.slack.com/ or https://acme.enterprise.slack.com/).
 */
export function fallbackLink(base, channel, ts, threadTS) {
  if (!base) return undefined;
  let link = `${base.replace(/\/+$/, "")}/archives/${channel}/p${ts.replace(".", "")}`;
  if (threadTS && threadTS !== ts) link += `?thread_ts=${threadTS}&cid=${channel}`;
  return link;
}

/** Checks Slack's signature on a request (https://api.slack.com/authentication/verifying-requests-from-slack). */
export async function verify(secret, timestamp, body, signature, now = Date.now() / 1000) {
  if (!secret || !timestamp || !signature || Math.abs(now - Number(timestamp)) > 300) return false;
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`v0:${timestamp}:${body}`));
  const expected = "v0=" + [...new Uint8Array(mac)].map((b) => b.toString(16).padStart(2, "0")).join("");
  if (expected.length !== signature.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= expected.charCodeAt(i) ^ signature.charCodeAt(i);
  return diff === 0;
}

/**
 * What Rover sends to read and change its Slack tasks: SHA-256 of "rover-inbox:" + the Slack user
 * token, in hex (the prefix is from when this only guarded the shortcut's inbox).
 * Rover and the Worker both hold the token, so neither needs another secret, and the token
 * itself never travels. Must match SlackTaskServer.key in the app.
 */
export async function roverKey(token) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`rover-inbox:${token}`));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** Compares two strings without stopping at the first difference. */
export function sameText(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

// Due dates offered in the shortcut's window, in the user's own time zone (from Slack).

const WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

/** The wall-clock date and time of `date` in time zone `tz`. */
export function localParts(date, tz) {
  const parts = Object.fromEntries(
    new Intl.DateTimeFormat("en-US", {
      timeZone: tz, hourCycle: "h23", weekday: "short",
      year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit",
    }).formatToParts(date).map((p) => [p.type, p.value]),
  );
  return { y: +parts.year, m: +parts.month, d: +parts.day, h: +parts.hour % 24, min: +parts.minute, weekday: WEEKDAYS.indexOf(parts.weekday) };
}

/** The moment it's y-m-d h:min on the clock in time zone `tz`. */
export function zonedDate(tz, y, m, d, h, min) {
  const wanted = Date.UTC(y, m - 1, d, h, min);
  let t = wanted;
  // Correct by the zone's offset at that moment; twice, so a DST change in between settles.
  for (let i = 0; i < 2; i++) {
    const p = localParts(new Date(t), tz);
    t += wanted - Date.UTC(p.y, p.m - 1, p.d, p.h, p.min);
  }
  return new Date(t);
}

const iso = ({ y, m, d }) => `${y}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;

/** A due date as Rover keeps it: the day in the user's zone, and the moment (Unix seconds). */
export function dueAt(date, tz) {
  return { day: iso(localParts(date, tz)), time: Math.round(date.getTime() / 1000) };
}

/** "Thu, Nov 12, 3:30 PM" in the user's zone. */
export function dueLabel(due, tz) {
  return new Intl.DateTimeFormat("en-US", { timeZone: tz, weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" })
    .format(new Date(due.time * 1000));
}

/**
 * The quick choices: no due date, in an hour, in three hours, tomorrow morning and next Monday morning. Each value is
 * "none", a due date as JSON, or {"after": seconds}, which counts from when the window is submitted.
 */
export function dueOptions(now, tz) {
  const today = localParts(now, tz);
  // 9 AM, n days from today.
  const nineAM = (n) => {
    const day = new Date(Date.UTC(today.y, today.m - 1, today.d + n));
    return { day, value: JSON.stringify(dueAt(zonedDate(tz, day.getUTCFullYear(), day.getUTCMonth() + 1, day.getUTCDate(), 9, 0), tz)) };
  };
  const options = [
    { label: "No due date", value: "none" },
    { label: "In 1 hour", value: JSON.stringify({ after: 3600 }) },
    { label: "In 3 hours", value: JSON.stringify({ after: 3 * 3600 }) },
    { label: "Tomorrow, 9:00 AM", value: nineAM(1).value },
  ];
  // On a Sunday, tomorrow already is Monday; on a Monday, it's the one a week away.
  const toMonday = (8 - today.weekday) % 7 || 7;
  if (toMonday > 1) {
    const monday = nineAM(toMonday);
    options.push({ label: `Next Monday, ${MONTHS[monday.day.getUTCMonth()]} ${monday.day.getUTCDate()}, 9:00 AM`, value: monday.value });
  }
  return options;
}

/** The due date for a quick choice submitted at `now`, or undefined; "in an hour" lands on the minute. */
export function chosenDue(value, now, tz) {
  if (!value || value === "none") return undefined;
  const choice = JSON.parse(value);
  if (choice.after === undefined) return choice;
  return dueAt(new Date(Math.round((now.getTime() + choice.after * 1000) / 60000) * 60000), tz);
}

/**
 * The Add to Rover reacji, and the due date each sets (the shortcut's quick choices): rover (none),
 * rover-1h, rover-3h, rover-tomorrow (9 AM) and rover-monday (9 AM next Monday; tomorrow on a
 * Sunday). Returns { due } for one of them (due undefined for plain rover), or null for any other.
 */
export function reacjiDue(name, now, tz) {
  const options = dueOptions(now, tz);
  const nineAM = (n) => {
    const today = localParts(now, tz);
    const day = new Date(Date.UTC(today.y, today.m - 1, today.d + n));
    return dueAt(zonedDate(tz, day.getUTCFullYear(), day.getUTCMonth() + 1, day.getUTCDate(), 9, 0), tz);
  };
  switch (name) {
    case "rover": return { due: undefined };
    case "rover-1h": return { due: chosenDue(options[1].value, now, tz) };
    case "rover-3h": return { due: chosenDue(options[2].value, now, tz) };
    case "rover-tomorrow": return { due: nineAM(1) };
    case "rover-monday": return { due: nineAM((8 - localParts(now, tz).weekday) % 7 || 7) };
    default: return null;
  }
}
