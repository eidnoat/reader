// When sync happens.
//
// Changes made in the mobile apps previously only arrived when the reader
// happened to collect or delete a word, or restarted the browser. Two triggers
// were added: a periodic alarm, and opening the vocabulary book.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const worker = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
const page = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
const manifest = JSON.parse(fs.readFileSync(path.join(SRC, "..", "manifest.json"), "utf8"));

test("the alarms permission is declared", () => {
  assert.ok(manifest.permissions.includes("alarms"));
});

test("a periodic sync alarm is created and handled", () => {
  assert.match(worker, /chrome\.alarms\.create\(SYNC_ALARM/);
  assert.match(worker, /chrome\.alarms\.onAlarm\.addListener/);
  // The handler must actually sync, not just exist.
  const listener = worker.slice(worker.indexOf("chrome.alarms.onAlarm.addListener"));
  assert.match(listener.slice(0, 260), /runSync\(\)/);
});

test("the period is not below Chrome's floor", () => {
  const match = worker.match(/SYNC_PERIOD_MINUTES\s*=\s*(\d+)/);
  assert.ok(match, "period must be a named constant");
  const minutes = Number(match[1]);
  assert.ok(minutes >= 0.5, "chrome.alarms rejects periods under 30 seconds");
  assert.ok(minutes <= 60, `${minutes}m is more frequent than this data needs`);
});

test("the alarm is recreated on startup and on install", () => {
  // `create` with the same name replaces the old alarm, so calling it on both
  // events keeps the period correct after an update.
  for (const event of ["onStartup", "onInstalled"]) {
    const at = worker.indexOf(`chrome.runtime.${event}`);
    assert.ok(at > 0, `${event} listener missing`);
    const block = worker.slice(at, at + 400);
    assert.match(block, /ensureSyncAlarm\(\)/, `${event} should recreate the alarm`);
  }
});

test("startup syncs immediately instead of after the debounce", () => {
  // Nothing user-initiated competes with a startup pass, and the 2s delay left a
  // window where the worker could be evicted before the sync ran.
  const startup = worker.slice(worker.indexOf("chrome.runtime.onStartup"));
  // Stop at the end of this listener, or the next one's scheduleSync() leaks in.
  const block = startup.slice(0, startup.indexOf("});"));
  assert.match(block, /runSync\(\)/);
  assert.doesNotMatch(block, /scheduleSync\(\)/);
});

test("mutation handlers still debounce", () => {
  // Collecting three words in a row must still produce one sync.
  for (const type of ["vocab:add", "vocab:remove", "vocab:mastered"]) {
    const at = worker.indexOf(`"${type}"`);
    assert.ok(at > 0, type);
    assert.match(worker.slice(at, at + 420), /scheduleSync\(\)/, `${type} should debounce`);
  }
});

test("opening the vocabulary book triggers a sync", () => {
  const boot = page.slice(page.indexOf("async function boot()"));
  const body = boot.slice(0, boot.indexOf("\n}"));
  assert.match(body, /vocab:syncNow/);
  // Only when sync is configured; otherwise there is nothing to call.
  assert.match(body, /if \(!el\("syncNow"\)\.hidden\)/);
});

test("the book renders local data before waiting on the network", () => {
  const boot = page.slice(page.indexOf("async function boot()"));
  const body = boot.slice(0, boot.indexOf("\n}"));
  const reloadAt = body.indexOf("await reload");
  const syncAt = body.indexOf("vocab:syncNow");
  assert.ok(reloadAt > 0 && syncAt > reloadAt, "local render must come first");
});

test("no context-menu entry is registered", () => {
  // Selecting a word already opens the card, so a right-click entry would be a
  // second route to the same action inside someone else's menu.
  for (const file of ["background.js", "content.js"]) {
    const text = fs.readFileSync(path.join(SRC, file), "utf8");
    assert.ok(!text.includes("contextMenus"), `${file} still registers a context menu`);
    assert.ok(!text.includes("vocab:contextMenu"), `${file} still handles the message`);
  }
  assert.ok(
    !manifest.permissions.includes("contextMenus"),
    "the permission is no longer needed",
  );
});

test("a sync requested mid-pass is repeated, not dropped", () => {
  // The old `if (syncInFlight) return skipped` silently discarded the request
  // that carried a new bucket, so writing continued to the previous one.
  const fn = worker.slice(worker.indexOf("async function runSync()"));
  const body = fn.slice(0, fn.indexOf("\n}"));
  assert.match(body, /syncAgainRequested = true/, "mid-pass requests set a flag");
  assert.doesNotMatch(body, /reason: "already running"/, "requests must not be discarded");
  assert.match(body, /do \{/, "the pass repeats");
  assert.match(body, /while \(syncAgainRequested\)/);
});

test("saving waits for a pass started under the old settings", () => {
  const handler = worker.slice(worker.indexOf('"vocab:saveSyncSettings"'));
  const body = handler.slice(0, handler.indexOf("\n  },"));
  const saveAt = body.indexOf("await saveSettings");
  const waitAt = body.indexOf("await syncInFlight");
  const syncAt = body.indexOf("await runSync()");
  assert.ok(saveAt > 0, "settings are written");
  assert.ok(waitAt > saveAt, "waits for the in-flight pass");
  assert.ok(syncAt > waitAt, "then syncs with the new configuration");
});

test("the configuration is read when the pass starts, not by the caller", () => {
  const store = fs.readFileSync(path.join(SRC, "syncstore.js"), "utf8");
  const fn = store.slice(store.indexOf("export async function syncAll"));
  assert.match(fn.slice(0, 400), /await loadSettings\(\)/);
});

test("the save result names the bucket now in effect", () => {
  assert.match(worker, /active: await describeActiveTarget\(\)/);
  const page = fs.readFileSync(path.join(SRC, "options.js"), "utf8");
  assert.match(page, /result\.active && result\.active\.bucket/);
  assert.match(page, /Now syncing to/);
});
