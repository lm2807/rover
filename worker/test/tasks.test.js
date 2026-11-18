import assert from "node:assert/strict";
import { test } from "node:test";
import { changedRow, newRow, wire } from "../src/tasks.js";

const NOW = 1794950000;

test("a new task keeps what Rover sends and reads back the same", () => {
  const row = newRow({
    title: "  Check the certs ", text: "Check the certs\nby Friday", link: "https://acme.slack.com/archives/C1/p1700000000123456",
    author: "Jane Doe", channel: "platform", due: { day: "2026-11-20", time: 1795190400 },
  }, "t1", NOW);
  assert.deepEqual(wire(row), {
    id: "t1", title: "Check the certs", completed: false, createdAt: NOW, updatedAt: NOW,
    text: "Check the certs\nby Friday", link: "https://acme.slack.com/archives/C1/p1700000000123456",
    author: "Jane Doe", channel: "platform", due: { day: "2026-11-20", time: 1795190400 },
  });
  assert.deepEqual(wire(newRow({ title: "Hi", due: { day: "2026-11-20" } }, "t2", NOW)).due, { day: "2026-11-20" });
});

test("refuses tasks Rover couldn't show", () => {
  assert.ok(newRow({ title: "  " }, "t", NOW).error);
  assert.ok(newRow({ title: "x", link: "javascript:alert(1)" }, "t", NOW).error);
  assert.ok(newRow({ title: "x", due: { day: "Friday" } }, "t", NOW).error);
  assert.ok(newRow({ title: "x", due: { day: "2026-11-20", time: "9am" } }, "t", NOW).error);
});

test("moved-in tasks keep when they were made and finished", () => {
  const row = newRow({ title: "Old", importKey: "reminder:ABC", createdAt: 1794000000, completed: true, completedAt: 1794100000 }, "t", NOW);
  assert.equal(row.import_key, "reminder:ABC");
  assert.equal(row.created_at, 1794000000);
  assert.equal(row.completed_at, 1794100000);
});

test("changes apply only the fields sent", () => {
  const row = newRow({ title: "Old", due: { day: "2026-11-20", time: 1795190400 } }, "t", NOW);
  const renamed = changedRow(row, { title: "New" }, NOW + 1);
  assert.equal(renamed.title, "New");
  assert.equal(renamed.due_day, "2026-11-20");
  assert.equal(renamed.updated_at, NOW + 1);

  const cleared = changedRow(row, { due: null }, NOW + 1);
  assert.equal(cleared.due_day, null);
  assert.equal(cleared.due_time, null);

  const done = changedRow(row, { completed: true }, NOW + 2);
  assert.equal(done.completed_at, NOW + 2);
  assert.equal(changedRow(done, { completed: true }, NOW + 9).completed_at, NOW + 2, "completing again keeps the first time");
  assert.equal(changedRow(done, { completed: false }, NOW + 3).completed_at, null);

  assert.ok(changedRow(row, { title: "" }, NOW).error);
  assert.ok(changedRow(row, { completed: "yes" }, NOW).error);
});
