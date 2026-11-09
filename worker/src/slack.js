// The pieces of Rover's Slack code the shortcut needs, ported from the Swift app
// (SlackListSchema, SlackText, SlackShortcutListener) so items are made the same way.

/** Which columns of a Slack List hold the title, message link and assignee. */
export function schema(list) {
  const columns = (list?.list_metadata?.schema ?? [])
    .filter((c) => c.id && c.type)
    .map((c) => ({ id: c.id, type: c.type, name: c.name ?? "", primary: !!c.is_primary_column }));
  const first = (...types) => {
    for (const type of types) {
      const column = columns.find((c) => c.type === type);
      if (column) return column;
    }
  };
  const named = (type, pattern) => columns.find((c) => c.type === type && new RegExp(pattern, "i").test(c.name));
  const people = columns.filter((c) => c.type === "user");
  return {
    title: columns.find((c) => c.primary) ?? first("text", "rich_text"),
    message: first("message"),
    link: first("link"),
    assignee: first("todo_assignee", "assignee") ?? named("user", "assign|owner") ?? (people.length === 1 ? people[0] : undefined),
  };
}

const richText = (text) => [
  { type: "rich_text", elements: [{ type: "rich_text_section", elements: [{ type: "text", text }] }] },
];

/** `initial_fields` for a new item. */
export function cells(columns, { title, messageURL, assignees }) {
  const out = [];
  if (columns.title) out.push({ column_id: columns.title.id, rich_text: richText(title) });
  if (messageURL) {
    if (columns.message) out.push({ column_id: columns.message.id, message: [messageURL] });
    else if (columns.link)
      out.push({ column_id: columns.link.id, link: [{ original_url: messageURL, display_as_url: false, display_name: "Slack message" }] });
  }
  if (assignees?.length && columns.assignee) out.push({ column_id: columns.assignee.id, user: assignees });
  return out;
}

/** Slack's markup (<url|label>, <@U123>, &amp;) as plain text. */
export function plain(text) {
  return text
    .replace(/<([^>]*)>/g, (_, inner) => {
      const [target, label] = inner.split("|", 2);
      if (label !== undefined) return target.startsWith("#") ? `#${label}` : label;
      if (inner.startsWith("@")) return "@someone";
      if (inner.startsWith("!")) return "@" + inner.slice(1);
      return inner;
    })
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&amp;", "&");
}

/** A short title from a message: its first non-empty line, trimmed. */
export function title(text, limit = 200) {
  const line = plain(text ?? "").split(/\r?\n/).map((l) => l.trim()).find((l) => l) ?? "";
  return line.length > limit ? line.slice(0, limit - 1).trimEnd() + "…" : line;
}

/** A message link built by hand, when Slack won't give one. */
export function fallbackLink(domain, channel, ts, threadTS) {
  if (!domain) return undefined;
  let link = `https://${domain}.slack.com/archives/${channel}/p${ts.replace(".", "")}`;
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
