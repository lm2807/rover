import assert from "node:assert/strict";
import { test } from "node:test";
import { cells, fallbackLink, schema, title, verify } from "../src/slack.js";

test("finds the title, message and assignee columns", () => {
  const columns = schema({
    list_metadata: {
      schema: [
        { id: "C1", type: "text", name: "Name", is_primary_column: true },
        { id: "C2", type: "message", name: "Message" },
        { id: "C3", type: "todo_assignee", name: "Assignee" },
      ],
    },
  });
  assert.equal(columns.title.id, "C1");
  assert.equal(columns.message.id, "C2");
  assert.equal(columns.assignee.id, "C3");
  assert.deepEqual(cells(columns, { title: "Fix it", messageURL: "https://x.slack.com/archives/C/p1", assignees: ["U1"] }), [
    { column_id: "C1", rich_text: [{ type: "rich_text", elements: [{ type: "rich_text_section", elements: [{ type: "text", text: "Fix it" }] }] }] },
    { column_id: "C2", message: ["https://x.slack.com/archives/C/p1"] },
    { column_id: "C3", user: ["U1"] },
  ]);
});

test("titles come from the first line, without Slack markup", () => {
  assert.equal(title("\n  Ping <@U123> about <https://a.example|the doc> &amp; more\nsecond"), "Ping @someone about the doc & more");
  assert.equal(title(""), "");
});

test("builds a message link when Slack won't", () => {
  assert.equal(fallbackLink("acme", "C1", "1700000000.123456"), "https://acme.slack.com/archives/C1/p1700000000123456");
  assert.equal(fallbackLink("acme", "C1", "1700000000.123456", "1699999999.000100"),
    "https://acme.slack.com/archives/C1/p1700000000123456?thread_ts=1699999999.000100&cid=C1");
  assert.equal(fallbackLink(undefined, "C1", "1.2"), undefined);
});

test("accepts only Slack's signature, and only when fresh", async () => {
  // The worked example from Slack's docs.
  const secret = "8f742231b10e8888abcd99yyyzzz85a5";
  const body = "token=xyzz0WbapA4vBCDEFasx0q6G&team_id=T1DC2JH3J&team_domain=testteamnow&channel_id=G8PSS9T3V&channel_name=foobar&user_id=U2CERLKJA&user_name=roadrunner&command=%2Fwebhook-collect&text=&response_url=https%3A%2F%2Fhooks.slack.com%2Fcommands%2FT1DC2JH3J%2F397700885554%2F96rGlfmibIGlgcZRskXaIFfN&trigger_id=398738663015.47445629121.803a0bc887a14d10d2c447fce8b6703c";
  const signature = "v0=a2114d57b48eac39b9ad189dd8316235a7b4a8d21a10bd27519666489c69b503";
  assert.equal(await verify(secret, "1531420618", body, signature, 1531420618), true);
  assert.equal(await verify(secret, "1531420618", body + "x", signature, 1531420618), false);
  assert.equal(await verify(secret, "1531420618", body, signature, 1531420618 + 3600), false);
});
