// Sync settings page, aligned with the native cloud-sync screen.
//
// The reader's rule is: the switch sits on top with a status line, the fields
// dim and disable (they do not disappear), and Save is disabled rather than
// failing on click. The browser page follows that exactly.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const html = fs.readFileSync(path.join(SRC, "wordbook.html"), "utf8");
const page = fs.readFileSync(path.join(SRC, "options.js"), "utf8");
const s3 = fs.readFileSync(path.join(SRC, "s3.js"), "utf8");
const store = fs.readFileSync(path.join(SRC, "syncstore.js"), "utf8");

test("sync is a switch with a status line above the fields", () => {
  assert.match(html, /<label class="switch">/);
  assert.match(html, /id="enabled" role="switch"/);
  assert.ok(
    html.indexOf('id="backendStatus"') < html.indexOf('id="syncDetails"'),
    "the status line sits above the fields, as in the reader",
  );
});

test("fields dim and disable rather than disappearing", () => {
  // Hiding them made the card look empty and left Save with nothing to save.
  assert.match(html, /id="syncDetails" class="greyable"/);
  assert.doesNotMatch(html, /id="syncDetails"[^>]*hidden/);
  assert.match(html, /\.greyable\[data-off="true"\]\s*\{\s*opacity:\s*\.45/);
  const fn = page.slice(page.indexOf("function syncStateChanged()"));
  const body = fn.slice(0, fn.indexOf("\n}"));
  assert.match(body, /syncDetailsEl\.dataset\.off = String\(!on\)/);
  assert.match(body, /input\.disabled = !on/);
});

test("Save is disabled unless sync is on and every field is filled", () => {
  const fn = page.slice(page.indexOf("function syncStateChanged()"));
  const body = fn.slice(0, fn.indexOf("\n}"));
  assert.match(body, /const complete = REQUIRED\.every/);
  assert.match(body, /const active = on && complete/);
  assert.match(body, /saveEl\.disabled = !active/);
  // Bucket is absent: it has a default, so it cannot block Save.
  assert.match(page, /const REQUIRED = \["endpoint", "accessKey", "secretKey"\]/);
});

test("typing re-evaluates the Save button", () => {
  // The switch has its own handler now (it also persists "off"); every required
  // field still just re-evaluates the state.
  assert.match(page, /enabledEl\.addEventListener\("change"/);
  assert.match(page, /for \(const id of REQUIRED\) \{[\s\S]{0,120}"input", syncStateChanged/);
});

test("turning sync off always confirms and then clears the saved configuration", () => {
  // Every off transition is destructive: it asks first, then deletes the
  // stored configuration and credential so enabling again starts from blank.
  const listener = page.slice(page.indexOf('enabledEl.addEventListener("change"'));
  const body = listener.slice(0, listener.indexOf("});"));
  assert.match(body, /openDisableConfirm\(\)/);
  assert.match(html, /id="confirmDisable"/);
  assert.match(html, /id="confirmDisableTitle">Turn off cloud sync\?</);
  assert.match(html, /id="confirmDisableCancel"/);
  assert.match(html, /id="confirmDisableOk"/);
  assert.match(page, /send\("vocab:clearSyncSettings"\)/);
  assert.match(page, /fillForm\(null\)/);
});

test("the status line has only active or off states", () => {
  const fn = page.slice(page.indexOf("function backendLabel("));
  const body = fn.slice(0, fn.indexOf("\n}"));
  assert.match(body, /"S3"/);
  assert.match(body, /settings\.bucket \|\| DEFAULT_BUCKET/);
  const stateStart = page.indexOf("function syncStateChanged()");
  const state = page.slice(stateStart, page.indexOf("\n}", stateStart));
  assert.match(state, /backendLabel\(savedSettings\)/);
  assert.match(state, /"● Off"/);
  assert.doesNotMatch(page, /Not configured|Ready — turn sync on/);
});

test("there is no separate Last sync section", () => {
  // The reader folds it into the sync card; a second panel showing
  // "Skipped (sync disabled)" is noise.
  assert.doesNotMatch(html, /id="lastSyncSection"/);
  assert.match(html, /id="lastSync"/);
  const fn = page.slice(page.indexOf("function describeLastSync("));
  assert.match(fn.slice(0, 400), /last\.skipped\) return ""/);
});

test("a failed save keeps the draft in place and explains why", () => {
  const save = page.slice(page.indexOf('document.getElementById("save")'));
  assert.match(save, /if \(!result\.saved\)/);
  assert.doesNotMatch(save, /enabledEl\.checked = false/);
  assert.match(save, /setStatus\(`Not saved\./);
});

test("save verifies the connection before storing anything", () => {
  const bg = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
  assert.match(bg, /const check = await verifySettings\(settings\)/);
  assert.match(bg, /if \(!check\.ok\) return \{ saved: false/);
});

test("the probe is a one-object listing, like the native client", () => {
  // A HEAD on an invented key also returns 404, so it cannot tell bad
  // credentials from an empty bucket.
  const body = s3.slice(s3.indexOf("async testConnection()"));
  assert.match(body.slice(0, 600), /\["list-type", "2"\], \["max-keys", "1"\]/);
});

test("failures are explained in terms a reader can act on", () => {
  assert.match(store, /Access denied \(HTTP/);
  assert.match(store, /Bucket or prefix not found/);
  assert.match(store, /CORS policy/);
});

test("the wordbook hides Sync unless the configuration is complete", () => {
  const book = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
  const fn = book.slice(book.indexOf("async function refreshSyncButton()"));
  const body = fn.slice(0, fn.indexOf("\n}"));
  for (const field of ["endpoint", "accessKey", "secretKey"]) {
    assert.ok(body.includes(`settings.${field}`), `${field} must be required`);
  }
  assert.ok(!body.includes("settings.bucket"), "bucket has a default, so it cannot gate the button");
});

test("the page loads the stored configuration on open", () => {
  // Without this the form opened blank while the word book -- which does load
  // its settings -- still showed a Sync button. Data was syncing fine; the two
  // halves of the same configuration just disagreed.
  assert.match(page, /^refresh\(\)\.catch\(/m, "refresh() must run at load");
  const fn = page.slice(page.indexOf("async function refresh()"));
  const body = fn.slice(0, fn.indexOf("\n}"));
  assert.match(body, /vocab:syncStatus/);
  assert.match(body, /fillForm\(settings\)/);
});

test("both pages read the configuration through the same message", () => {
  const book = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
  // Same source of truth, so they cannot disagree about what is configured.
  assert.match(page, /send\("vocab:syncStatus"\)/);
  assert.match(book, /send\("vocab:syncStatus"\)/);
});


test("bucket is not required: an empty one means the reader's default", () => {
  // reader-model::effective_s3_bucket falls back to "reader", so an empty box is
  // a valid choice, not something to block Save on.
  const model = fs.readFileSync(
    path.join(import.meta.dirname, "..", "..", "crates/reader-model/src/sync.rs"),
    "utf8",
  );
  const fallback = model.match(/DEFAULT_S3_BUCKET: &str = "([^"]+)"/)[1];
  assert.equal(fallback, "reader");

  assert.match(page, new RegExp(`DEFAULT_BUCKET = "${fallback}"`));
  const required = page.match(/const REQUIRED = \[([^\]]*)\]/)[1];
  assert.ok(!required.includes("bucket"), "bucket must not be a required field");
  for (const field of ["endpoint", "accessKey", "secretKey"]) {
    assert.ok(required.includes(field), `${field} is genuinely required`);
  }
});

test("an empty bucket is stored as the default, not as empty", () => {
  assert.match(
    page,
    /bucket: document\.getElementById\("bucket"\)\.value\.trim\(\) \|\| DEFAULT_BUCKET/,
  );
});

test("the status line shows the effective bucket", () => {
  const fn = page.slice(page.indexOf("function backendLabel("));
  const body = fn.slice(0, fn.indexOf("\n}"));
  assert.match(body, /settings\.bucket \|\| DEFAULT_BUCKET/);
});

test("the bucket label stays a label, with the default as a hint", () => {
  // Making the label follow the input removed the field's name entirely: the
  // label and the box both read "test".
  assert.match(html, /<label for="bucket">Bucket<\/label>/);
  assert.doesNotMatch(html, /id="bucketLabel"/, "the label must not be rewritten");
  assert.match(html, /id="bucketHint"/);
  assert.match(page, /bucketHintEl\.hidden = Boolean\(typedBucket\)/);
  assert.match(page, /Defaults to/);
  // Typing still refreshes the hint.
  assert.match(page, /bucketEl\.addEventListener\("input", syncStateChanged\)/);
});

test("required fields are marked in the UI", () => {
  for (const field of ["endpoint", "accessKey", "secretKey"]) {
    const label = html.match(new RegExp(`<label for="${field}">([^<]*)<span class="req"`));
    assert.ok(label, `${field} needs a required marker`);
  }
  assert.ok(!/for="bucket"[^>]*>[^<]*<span class="req"/.test(html), "bucket is optional");
});

test("a disabled Save explains what is missing", () => {
  assert.match(html, /id="missingHint" hidden/);
  assert.match(page, /missingHintEl\.hidden = !\(on && missing\)/);
  assert.match(page, /Fill in \$\{missing\} to save/);
  // Separate from #status, which reports save results and must not be clobbered.
  assert.doesNotMatch(page, /setStatus\(`Fill in/);
});

test("the settings page is a two-column dialog with two sections", () => {
  // One tall column gave no sense of how the page is organised; the reader's
  // own settings window is a floating dialog with navigation on the left.
  assert.match(html, /class="dialog"/);
  assert.match(html, /class="sidebar"/);
  assert.match(html, /class="nav-item" id="navSync" data-section="sync"/);
  assert.match(html, /class="nav-item" id="navBackup" data-section="backup"/);
  assert.match(html, /id="panel-sync"/);
  assert.match(html, /id="panel-backup" hidden/);
  assert.match(html, /id="sectionTitle">Cloud Sync</);
});

test("the navigation switches the visible panel", () => {
  assert.match(page, /function showSection\(name\)/);
  assert.match(page, /document\.getElementById\(`panel-\$\{key\}`\)\.hidden = key !== target/);
  assert.match(page, /showSection\("sync"\)/);
  assert.match(page, /addEventListener\("click", \(\) => showSection\(item\.dataset\.section\)\)/);
});

test("turning sync off deletes the stored configuration in the worker", () => {
  const bg = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
  assert.match(bg, /"vocab:clearSyncSettings"/);
  assert.match(bg, /await clearSettings\(\)/);
  assert.match(store, /export async function clearSettings\(\)/);
  assert.match(store, /export function isSettingsComplete\(settings\)/);
  assert.match(bg, /!isSettingsComplete\(settings\)/);
  assert.match(store, /!isSettingsComplete\(config\)/);
});

test("saving verifies write permission and sync writes use ETags", () => {
  const bg = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
  const s3src = fs.readFileSync(path.join(SRC, "s3.js"), "utf8");
  assert.match(store, /const write = await client\.testWrite\(\)/);
  assert.match(s3src, /async testWrite\(\)/);
  assert.match(s3src, /async getWithEtag\(/);
  assert.match(s3src, /headers\["if-match"\] = ifMatch/);
  assert.match(s3src, /headers\["if-none-match"\] = ifNoneMatch/);
  assert.match(store, /error\.preconditionFailed/);
  assert.match(store, /if-match and if-none-match/);
  assert.match(bg, /const check = await verifySettings\(settings\)/);
});
