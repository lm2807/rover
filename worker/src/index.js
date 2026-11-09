// Rover's "Add to Rover" Slack message shortcut, always on. Slack sends the shortcut here
// (Interactivity Request URL); the Worker adds the message to your Slack List as Rover's
// Mac app did, then replies with a note only you see. It acts only for the token's owner.
import { cells, fallbackLink, schema, title, verify } from "./slack.js";

const CALLBACK_ID = "rover_add_to_list";

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (request.method === "GET" && url.pathname === "/") {
      const ready = !!(env.SLACK_SIGNING_SECRET && env.SLACK_USER_TOKEN && env.LIST_ID);
      return new Response(ready ? "Rover's Slack shortcut is ready.\n" : "Rover's Slack shortcut is missing its secrets.\n",
        { status: ready ? 200 : 503 });
    }
    // Whether the token works and can read the List; says only yes or Slack's error code.
    if (request.method === "GET" && url.pathname === "/check") {
      const result = {};
      for (const [name, call] of [
        ["token", () => slack(env, "auth.test", {})],
        ["list", () => slack(env, "slackLists.items.list", { list_id: env.LIST_ID, limit: 1, include_list: true }, { json: true })],
      ]) {
        result[name] = await call().then(() => "ok", (error) => error.code ?? "error");
      }
      return Response.json(result, { status: result.token === "ok" && result.list === "ok" ? 200 : 503 });
    }
    if (request.method !== "POST" || url.pathname !== "/slack/interactivity") return new Response("Not found", { status: 404 });

    const body = await request.text();
    const ok = await verify(env.SLACK_SIGNING_SECRET, request.headers.get("x-slack-request-timestamp"), body,
      request.headers.get("x-slack-signature"));
    if (!ok) return new Response("Bad signature", { status: 401 });

    let payload;
    try {
      payload = JSON.parse(new URLSearchParams(body).get("payload") ?? "");
    } catch {
      return new Response("Bad payload", { status: 400 });
    }
    // Slack wants an answer within 3 seconds; the work carries on after it.
    if (payload.type === "message_action" && payload.callback_id === CALLBACK_ID) {
      ctx.waitUntil(handle(payload, env));
    }
    return new Response("", { status: 200 });
  },
};

async function handle(payload, env) {
  const text = await addMessage(payload, env).catch((error) => `Rover couldn't add it. ${error.message}`);
  const replyURL = payload.response_url;
  // Only Slack's own reply address: it posts an ephemeral note only you see.
  if (replyURL && new URL(replyURL).protocol === "https:" && new URL(replyURL).hostname.endsWith(".slack.com")) {
    await fetch(replyURL, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ text }) });
  }
}

async function slack(env, method, body, { json = false } = {}) {
  const response = await fetch(`https://slack.com/api/${method}`, {
    method: "POST",
    headers: {
      authorization: `Bearer ${env.SLACK_USER_TOKEN}`,
      "content-type": json ? "application/json; charset=utf-8" : "application/x-www-form-urlencoded",
    },
    body: json ? JSON.stringify(body) : new URLSearchParams(body),
  });
  const result = await response.json().catch(() => ({ ok: false, error: `HTTP ${response.status}` }));
  if (!result.ok) throw new SlackError(result.error ?? "unknown_error");
  return result;
}

class SlackError extends Error {
  constructor(code) {
    super(
      ["invalid_auth", "not_authed", "token_revoked", "token_expired", "account_inactive"].includes(code)
        ? "Slack didn't accept Rover's token. Put a new User OAuth Token in the Worker (wrangler secret put SLACK_USER_TOKEN)."
        : code === "missing_scope"
          ? "Rover's Slack token is missing a scope. Reinstall the Slack app from Rover's manifest."
          : `Slack said ${code}.`,
    );
    this.code = code;
  }
}

async function addMessage(payload, env) {
  const message = payload.message ?? {};
  const userID = payload.user?.id;
  const channel = payload.channel?.id;
  if (!userID || !channel || !message.ts) return "Rover couldn't read that message.";

  // An internal app's shortcut shows for everyone in the workspace; only act for the token's owner.
  const me = await slack(env, "auth.test", {});
  if (me.user_id !== userID) return `This shortcut adds to ${me.user ?? "its owner"}'s Rover, so it only works for them.`;

  const name = title(message.text) || "Slack message";
  const link = await slack(env, "chat.getPermalink", { channel, message_ts: message.ts })
    .then((r) => r.permalink)
    .catch(() => fallbackLink(payload.team?.domain, channel, message.ts, message.thread_ts));

  const page = await slack(env, "slackLists.items.list", { list_id: env.LIST_ID, limit: 1, include_list: true }, { json: true });
  const columns = schema(page.list);
  const listName = page.list?.title || page.list?.name || "your Slack List";
  if (!columns.title) return `Rover couldn't find ${listName}'s title column.`;

  const create = (assignees) =>
    slack(env, "slackLists.items.create",
      { list_id: env.LIST_ID, initial_fields: cells(columns, { title: name, messageURL: link, assignees }) }, { json: true });

  if (!columns.assignee) {
    await create([]);
    return `Added to ${listName}: “${name}”. That List has no Assignee column, so it isn't assigned.`;
  }
  try {
    await create([userID]);
    return `Added to ${listName} and assigned to you: “${name}”`;
  } catch (error) {
    // Slack doesn't document how to fill a to-do List's own Assignee column; if it says no, add it unassigned.
    if (error instanceof SlackError && ["invalid_auth", "not_authed", "token_revoked", "token_expired"].includes(error.code)) throw error;
    await create([]);
    return `Added to ${listName}: “${name}”, but Slack wouldn't let Rover assign it (${error.message}).`;
  }
}
