import assert from "node:assert/strict";
import { test } from "node:test";
import { chosenDue, dueAt, dueLabel, dueOptions, fallbackLink, mentioned, plain, reacjiDue, roverKey, sameText, shownName, title, verify, zonedDate } from "../src/slack.js";

test("titles come from the first line, without Slack markup", () => {
  assert.equal(title("\n  Ping <@U123> about <https://a.example|the doc> &amp; more\nsecond"), "Ping @someone about the doc & more");
  assert.equal(title(""), "");
});

test("mentions read as the names Slack shows", () => {
  const text = "Hi <@U0ABCDEF12>. Ask <@W0GRID|kim> and <@U9UNKNOWN>, then <@U0ABCDEF12> again";
  assert.deepEqual(mentioned(text), ["U0ABCDEF12", "W0GRID", "U9UNKNOWN"]);
  assert.equal(plain(text, { U0ABCDEF12: "janed" }), "Hi @janed. Ask @kim and @someone, then @janed again");
  assert.equal(title(text, undefined, { U0ABCDEF12: "janed" }), "Hi @janed. Ask @kim and @someone, then @janed again");
  assert.equal(shownName({ name: "jane.doe", real_name: "Jane Doe", profile: { display_name: "janed", real_name: "Jane Doe" } }), "janed");
  assert.equal(shownName({ name: "jane.doe", profile: { display_name: "", real_name: "Jane Doe" } }), "Jane Doe");
});

test("builds a message link when Slack won't", () => {
  assert.equal(fallbackLink("https://acme.slack.com/", "C1", "1700000000.123456"), "https://acme.slack.com/archives/C1/p1700000000123456");
  assert.equal(fallbackLink("https://acme.enterprise.slack.com/", "C1", "1700000000.123456", "1699999999.000100"),
    "https://acme.enterprise.slack.com/archives/C1/p1700000000123456?thread_ts=1699999999.000100&cid=C1");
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

test("Rover's key is the token's hash, as Rover computes it", async () => {
  // The same vector is checked in the app (SlackTests.keyMatchesTheWorker).
  assert.equal(await roverKey("xoxp-test"), "6c4c7eb6e5aeda33784070df6e84a26fddadb007580616873bc89ca73ba39363");
  assert.notEqual(await roverKey("xoxp-test"), await roverKey("xoxp-other"));
  assert.equal(sameText("abc", "abc"), true);
  assert.equal(sameText("abc", "abd"), false);
  assert.equal(sameText(null, "abc"), false);
});

test("quick due dates follow the user's clock", () => {
  const tz = "America/Los_Angeles";
  // Tuesday, Nov 10 2026, 2:15 PM in Los Angeles (22:15 UTC).
  const tuesday = new Date(Date.UTC(2026, 10, 10, 22, 15));
  const options = dueOptions(tuesday, tz);
  assert.deepEqual(options.map((o) => o.label), ["No due date", "In 1 hour", "In 3 hours", "Tomorrow, 9:00 AM", "Next Monday, Nov 16, 9:00 AM"]);
  assert.deepEqual(JSON.parse(options[3].value), { day: "2026-11-11", time: Date.UTC(2026, 10, 11, 17, 0) / 1000 });
  assert.deepEqual(JSON.parse(options[4].value), { day: "2026-11-16", time: Date.UTC(2026, 10, 16, 17, 0) / 1000 });
  // Sunday: tomorrow is Monday, so it isn't offered twice. Monday: the one a week away.
  assert.equal(dueOptions(new Date(Date.UTC(2026, 10, 15, 20, 0)), tz).length, 4);
  assert.equal(dueOptions(new Date(Date.UTC(2026, 10, 16, 17, 0)), tz).at(-1).label, "Next Monday, Nov 23, 9:00 AM");
  // "In 3 hours" counts from submitting, rounded to the minute: 11:16 PM the same day.
  const submitted = new Date(Date.UTC(2026, 10, 11, 4, 15, 40));
  assert.deepEqual(chosenDue(options[2].value, submitted, tz), { day: "2026-11-10", time: Date.UTC(2026, 10, 11, 7, 16) / 1000 });
  assert.deepEqual(chosenDue(options[3].value, submitted, tz), JSON.parse(options[3].value));
  assert.equal(chosenDue("none", submitted, tz), undefined);
});

test("wall-clock times survive a daylight saving change", () => {
  // 9 AM on Nov 2 2026 in Los Angeles, the day after clocks go back (UTC-8).
  assert.equal(zonedDate("America/Los_Angeles", 2026, 11, 2, 9, 0).toISOString(), "2026-11-02T17:00:00.000Z");
  // 9 AM on Oct 31 2026, still UTC-7.
  assert.equal(zonedDate("America/Los_Angeles", 2026, 10, 31, 9, 0).toISOString(), "2026-10-31T16:00:00.000Z");
  assert.equal(dueLabel(dueAt(new Date("2026-11-12T23:30:00Z"), "America/Los_Angeles"), "America/Los_Angeles"), "Thu, Nov 12, 3:30 PM");
});

test("each reacji sets its due date, in the user's zone", () => {
  const tz = "America/Los_Angeles";
  // Wednesday, Nov 18 2026, 10:00:20 AM in Los Angeles.
  const now = new Date(Date.UTC(2026, 10, 18, 18, 0, 20));
  assert.deepEqual(reacjiDue("rover", now, tz), { due: undefined });
  assert.equal(reacjiDue("rover-1h", now, tz).due.time, Date.UTC(2026, 10, 18, 19, 0) / 1000);
  assert.equal(reacjiDue("rover-3h", now, tz).due.time, Date.UTC(2026, 10, 18, 21, 0) / 1000);
  assert.deepEqual(reacjiDue("rover-tomorrow", now, tz).due, { day: "2026-11-19", time: Date.UTC(2026, 10, 19, 17, 0) / 1000 });
  assert.deepEqual(reacjiDue("rover-monday", now, tz).due, { day: "2026-11-23", time: Date.UTC(2026, 10, 23, 17, 0) / 1000 });
  // On a Sunday, next Monday is tomorrow; on a Monday, it's a week away.
  assert.equal(reacjiDue("rover-monday", new Date(Date.UTC(2026, 10, 22, 18)), tz).due.day, "2026-11-23");
  assert.equal(reacjiDue("rover-monday", new Date(Date.UTC(2026, 10, 23, 18)), tz).due.day, "2026-11-30");
  assert.equal(reacjiDue("thumbsup", now, tz), null);
});
