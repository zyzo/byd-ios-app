import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { CommandLog, commandResult, commandSource } from "../src/commands.js";

function memorySql() {
  const db = new DatabaseSync(":memory:");
  return {
    exec(query, ...bindings) {
      const rows = db.prepare(query).all(...bindings.map((b) => (b === undefined ? null : b)));
      return { toArray: () => rows };
    },
  };
}

const NOW = new Date(Date.UTC(2026, 11, 15, 8, 0, 0));
const log = () => new CommandLog(memorySql(), { now: () => NOW });

function commandRequest(name, headers = {}, query = "") {
  return new Request(`http://container/command/${name}${query}`, { method: "POST", headers });
}

test("a cloud command from the widget is logged with its phone, IP and answer", () => {
  const commands = log();
  const id = commands.start(
    commandRequest(
      "trunk_open",
      {
        "X-Command-Source": "widget",
        "X-Command-Id": "abc",
        "X-Phone-Id": "phone-1",
        "X-Phone-Name": encodeURIComponent("Antoine’s iPhone"),
        "CF-Connecting-IP": "203.0.113.9",
        "User-Agent": "BYDWidget/1",
      },
      "?wait=false",
    ),
    "trunk_open",
  );
  commands.finish(id, { status: 200, result: commandResult(200, { command: "trunk_open", accepted: true }) });
  const [entry] = commands.list().commands;
  assert.equal(entry.command, "trunk_open");
  assert.equal(entry.channel, "cloud");
  assert.equal(entry.source, "widget");
  assert.equal(entry.phoneName, "Antoine’s iPhone");
  assert.equal(entry.ip, "203.0.113.9");
  assert.equal(entry.wait, false);
  assert.equal(entry.result, "accepted");
  assert.equal(entry.status, 200);
});

test("a command without a source header shows as unknown", () => {
  const commands = log();
  const id = commands.start(commandRequest("trunk_open"), "trunk_open");
  commands.finish(id, { status: 502, result: commandResult(502, { detail: "Service error" }), detail: "Service error" });
  const [entry] = commands.list().commands;
  assert.equal(entry.source, "unknown");
  assert.equal(entry.wait, true);
  assert.equal(entry.result, "failed");
  assert.equal(entry.detail, "Service error");
});

test("a retried request with the same command id gets its own row, marked as a repeat", () => {
  const commands = log();
  const headers = { "X-Command-Source": "app", "X-Command-Id": "same" };
  commands.start(commandRequest("unlock", headers), "unlock");
  commands.start(commandRequest("unlock", headers), "unlock");
  const entries = commands.list().commands;
  assert.equal(entries.length, 2);
  assert.equal(entries.filter((e) => e.detail === "repeat of an earlier request").length, 1);
});

test("Bluetooth reports are stored once, even when the app sends them again", () => {
  const commands = log();
  const body = {
    phoneId: "phone-1",
    phoneName: "iPhone",
    entries: [
      { id: "b1", command: "lock", source: "autolock", at: "2026-12-15T07:59:00Z", result: "confirmed" },
      { id: "b2", command: "trunk_open", source: "app", at: "2026-12-15T07:58:00Z", result: "not_confirmed" },
      { id: "bad", command: "lock" },
    ],
  };
  assert.deepEqual(commands.report(body), { stored: 2 });
  assert.deepEqual(commands.report(body), { stored: 0 });
  const entries = commands.list().commands;
  assert.deepEqual(entries.map((e) => [e.command, e.channel, e.source]), [
    ["lock", "bluetooth", "autolock"],
    ["trunk_open", "bluetooth", "app"],
  ]);
});

test("sources outside the app's list are kept but marked", () => {
  assert.equal(commandSource("Widget"), "widget");
  assert.equal(commandSource("curl"), "other:curl");
  assert.equal(commandSource(""), "unknown");
  assert.equal(commandSource(null), "unknown");
});

test("results read from the container's answer", () => {
  assert.equal(commandResult(200, { success: true }), "confirmed");
  assert.equal(commandResult(200, { success: false }), "not_confirmed");
  assert.equal(commandResult(200, { accepted: true }), "accepted");
  assert.equal(commandResult(404, { detail: "Unknown command x" }), "unknown_command");
  assert.equal(commandResult(401, null), "failed");
});

test("entries older than 90 days are pruned", () => {
  const sql = memorySql();
  let now = new Date(Date.UTC(2026, 6, 1));
  const commands = new CommandLog(sql, { now: () => now });
  commands.start(commandRequest("lock", { "X-Command-Source": "app" }), "lock");
  now = new Date(Date.UTC(2026, 11, 15));
  commands.start(commandRequest("unlock", { "X-Command-Source": "app" }), "unlock");
  commands.prune();
  assert.deepEqual(commands.list().commands.map((e) => e.command), ["unlock"]);
});
