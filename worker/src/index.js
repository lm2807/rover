// Rover's "Add to Rover" Slack message shortcut, always on. Slack sends the shortcut here
// (Interactivity Request URL). The Worker opens a window in Slack to confirm the title and pick a
// due date, then keeps the message in its inbox (Workers KV) until Rover on the Mac or iPhone
// collects it and saves it as a Slack task, and replies with a note only you see. It acts only
// for the token's owner.
import { chosenDue, dueAt, dueLabel, dueOptions, fallbackLink, inboxKey, plain, sameText, title, verify } from "./slack.js";

const CALLBACK_ID = "rover_add_to_list";
// The window that asks for the title and due date.
const VIEW_ID = "rover_add_task";
// Messages Rover hasn't collected are dropped after this long.
const KEEP_SECONDS = 30 * 24 * 3600;
// A message waiting in the window (draft:<id>) is dropped after this long.
const DRAFT_SECONDS = 3600;

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (request.method === "GET" && url.pathname === "/") {
      const ready = !!(env.SLACK_SIGNING_SECRET && env.SLACK_USER_TOKEN && env.INBOX);
      return new Response(ready ? "Rover's Slack shortcut is ready.\n" : "Rover's Slack shortcut is missing its secrets.\n",
        { status: ready ? 200 : 503 });
    }
    // Whether the token works and the inbox can be read; says only yes or the error code.
    if (request.method === "GET" && url.pathname === "/check") {
      const result = {};
      for (const [name, call] of [
        ["token", () => slack(env, "auth.test", {})],
        ["inbox", () => env.INBOX.list({ prefix: "msg:", limit: 1 })],
      ]) {
        result[name] = await call().then(() => "ok", (error) => error.code ?? "error");
      }
      return Response.json(result, { status: result.token === "ok" && result.inbox === "ok" ? 200 : 503 });
    }
    if (url.pathname === "/inbox" || url.pathname === "/inbox/done") return inbox(request, url, env);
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
      ctx.waitUntil(ask(payload, env).catch((error) => reply(payload.response_url, `Rover couldn't add it. ${error.message}`)));
    }
    if (payload.type === "view_submission" && payload.view?.callback_id === VIEW_ID) {
      const answer = read(payload.view);
      if (answer.errors) return Response.json({ response_action: "errors", errors: answer.errors });
      // How long Slack took to send it, and how long the Worker took to answer (timing only).
      const sent = Number(request.headers.get("x-slack-request-timestamp")) * 1000;
      console.log(`view_submission: arrived ${Date.now() - sent}ms after Slack sent it`);
      ctx.waitUntil(submit(payload, answer, env));
    }
    return new Response("", { status: 200 });
  },
};

/** GET /inbox lists waiting messages; POST /inbox/done {"ids": [...]} forgets the ones Rover saved. */
async function inbox(request, url, env) {
  if (!env.SLACK_USER_TOKEN || !sameText(request.headers.get("x-rover-inbox"), await inboxKey(env.SLACK_USER_TOKEN))) {
    return new Response("Not allowed", { status: 401 });
  }
  if (request.method === "GET" && url.pathname === "/inbox") {
    const messages = [];
    let cursor;
    do {
      const page = await env.INBOX.list({ prefix: "msg:", cursor });
      for (const key of page.keys) {
        const message = await env.INBOX.get(key.name, "json");
        if (message) messages.push(message);
      }
      cursor = page.list_complete ? undefined : page.cursor;
    } while (cursor);
    return Response.json({ messages });
  }
  if (request.method === "POST" && url.pathname === "/inbox/done") {
    const { ids } = await request.json().catch(() => ({}));
    if (!Array.isArray(ids)) return new Response("Rover needs the IDs it saved.", { status: 400 });
    await Promise.all(ids.filter((id) => typeof id === "string").map((id) => env.INBOX.delete(`msg:${id}`)));
    return Response.json({ ok: true });
  }
  return new Response("Not found", { status: 404 });
}

/** Posts a note only you see, through Slack's reply address for the shortcut. */
async function reply(replyURL, text) {
  if (!replyURL || new URL(replyURL).protocol !== "https:" || !new URL(replyURL).hostname.endsWith(".slack.com")) return;
  await fetch(replyURL, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ text }) });
}

async function slack(env, method, body) {
  const response = await fetch(`https://slack.com/api/${method}`, {
    method: "POST",
    headers: {
      authorization: `Bearer ${env.SLACK_USER_TOKEN}`,
      "content-type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams(body),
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

/**
 * The shortcut: keeps the message as a draft, then opens the window asking for its title and due
 * date. Slack's trigger for the window lasts 3 seconds, so the slower lookups (link, author) wait
 * until it's submitted. If the window can't open, the message is added as it is.
 */
async function ask(payload, env) {
  const message = payload.message ?? {};
  const userID = payload.user?.id;
  const channel = payload.channel?.id;
  if (!userID || !channel || !message.ts) return reply(payload.response_url, "Rover couldn't read that message.");

  // An internal app's shortcut shows for everyone in the org; only act for the token's owner.
  const [me, you] = await Promise.all([
    slack(env, "auth.test", {}),
    slack(env, "users.info", { user: userID }).catch(() => ({})),
  ]);
  if (me.user_id !== userID) {
    return reply(payload.response_url, `This shortcut adds to ${me.user ?? "its owner"}'s Rover, so it only works for them.`);
  }
  const tz = you.user?.tz || "UTC";
  const draft = {
    id: `${channel}-${message.ts}`,
    title: title(message.text) || "Slack message",
    text: plain(message.text ?? "").trim(),
    channel,
    channelName: payload.channel?.name && !payload.channel.name.startsWith("directmessage") ? payload.channel.name : undefined,
    ts: message.ts,
    threadTS: message.thread_ts,
    author: message.user,
    username: message.username,
    base: me.url ?? (payload.team?.domain && `https://${payload.team.domain}.slack.com/`),
    replyURL: payload.response_url,
    tz,
  };
  await env.INBOX.put(`draft:${draft.id}`, JSON.stringify(draft), { expirationTtl: DRAFT_SECONDS });
  try {
    await slack(env, "views.open", { trigger_id: payload.trigger_id, view: JSON.stringify(view(draft)) });
  } catch (error) {
    console.log(`views.open: ${error.code ?? error.message}`);
    await env.INBOX.delete(`draft:${draft.id}`);
    const added = await save(draft, { title: draft.title }, env);
    await reply(draft.replyURL, `${added} (Rover couldn't ask for a due date: ${error.message})`);
  }
}

/** The window: the task's title (from the message), quick due dates and a date-and-time picker. */
function view(draft) {
  const options = dueOptions(new Date(), draft.tz).map((o) => ({ text: { type: "plain_text", text: o.label }, value: o.value }));
  return {
    type: "modal",
    callback_id: VIEW_ID,
    private_metadata: draft.id,
    title: { type: "plain_text", text: "Add to Rover" },
    submit: { type: "plain_text", text: "Add" },
    close: { type: "plain_text", text: "Cancel" },
    blocks: [
      {
        type: "input", block_id: "title", label: { type: "plain_text", text: "Task" },
        element: { type: "plain_text_input", action_id: "title", initial_value: draft.title.slice(0, 3000) },
      },
      {
        type: "input", block_id: "due", label: { type: "plain_text", text: "Due" },
        element: { type: "radio_buttons", action_id: "due", options, initial_option: options[0] },
      },
      {
        type: "input", block_id: "when", optional: true, label: { type: "plain_text", text: "Or pick a date and time" },
        element: { type: "datetimepicker", action_id: "when" },
      },
      { type: "context", elements: [{ type: "mrkdwn", text: "Rover links the task back to this message. It shows in Rover's Slack tasks the next time Rover refreshes." }] },
    ],
  };
}

/** The window's answers, or the errors to show in it. */
function read(view) {
  const values = view.state?.values ?? {};
  const taskTitle = values.title?.title?.value?.trim();
  if (!taskTitle) return { errors: { title: "Give the task a title." } };
  const picked = values.when?.when?.selected_date_time;
  if (picked) {
    if (picked * 1000 < Date.now()) return { errors: { when: "That time has already passed." } };
    return { title: taskTitle, picked };
  }
  return { title: taskTitle, choice: values.due?.due?.selected_option?.value };
}

async function submit(payload, answer, env) {
  const draft = await env.INBOX.get(`draft:${payload.view.private_metadata}`, "json");
  if (!draft) return;
  try {
    // Only the person the window was opened for.
    if (payload.user?.id !== (await slack(env, "auth.test", {})).user_id) return;
    const due = answer.picked ? dueAt(new Date(answer.picked * 1000), draft.tz) : chosenDue(answer.choice, new Date(), draft.tz);
    const started = Date.now();
    const added = await save(draft, { title: answer.title, due }, env);
    await env.INBOX.delete(`draft:${draft.id}`);
    await reply(draft.replyURL, added);
    console.log(`submit: saved and replied in ${Date.now() - started}ms`);
  } catch (error) {
    await reply(draft.replyURL, `Rover couldn't add it. ${error.message}`);
  }
}

/** Puts the message in the inbox for Rover, with its link and author. Returns the note for Slack. */
async function save(draft, { title: taskTitle, due }, env) {
  const link = await slack(env, "chat.getPermalink", { channel: draft.channel, message_ts: draft.ts })
    .then((r) => r.permalink)
    .catch((error) => {
      // Only Slack's error code: never the message or the token.
      console.log(`chat.getPermalink: ${error.code ?? error.message}`);
      return fallbackLink(draft.base, draft.channel, draft.ts, draft.threadTS);
    });
  if (!link) return "Rover couldn't get a link to that message.";
  // Who wrote it, for the task's notes; the message is still saved without it.
  const author = draft.author
    ? await slack(env, "users.info", { user: draft.author })
      .then((r) => r.user?.profile?.real_name || r.user?.real_name || r.user?.name)
      .catch(() => undefined)
    : draft.username;

  await env.INBOX.put(`msg:${draft.id}`, JSON.stringify({
    id: draft.id,
    title: taskTitle,
    text: draft.text,
    link,
    author,
    channel: draft.channelName,
    due,
    addedAt: new Date().toISOString(),
  }), { expirationTtl: KEEP_SECONDS });
  const when = due ? `, due ${dueLabel(due, draft.tz)}` : "";
  return `Added to Rover: “${taskTitle}”${when}. It shows in Rover's Slack tasks the next time Rover refreshes.`;
}
