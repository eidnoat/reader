// Sync settings page: switch, collapse, and verify-before-save.
//
// Saving used to store whatever was typed, so a typo in the endpoint or a
// wrong secret only surfaced later as a failing sync. Save now checks the
// bucket first and, when it fails, leaves the switch off -- a configuration
// that cannot reach the bucket must not look enabled.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const html = fs.readFileSync(path.join(SRC, "options.html"), "utf8");
const page = fs.readFileSync(path.join(SRC, "options.js"), "utf8");
const s3 = fs.readFileSync(path.join(SRC, "s3.js"), "utf8");
const store = fs.readFileSync(path.join(SRC, "syncstore.js"), "utf8");

test("sync is a switch, not a checkbox", () => {
  assert.match(html, /<label class="switch">/);
  assert.match(html, /id="enabled" role="switch"/);
  // A styled track/knob replaces the native checkbox appearance.
  assert.match(html, /\.switch input:checked \+ \.track \{ background: var\(--accent\)/);
  assert.match(html, /\.switch input:focus-visible \+ \.track/);
});

test("credentials collapse when sync is off", () => {
  assert.match(html, /id="syncDetails" hidden/);
  assert.match(page, /syncDetailsEl\.hidden = !on/);
  // Called once on load so the stored state decides the initial visibility.
  assert.match(page, /\nenabledEl\.addEventListener\("change", syncEnabledChanged\);/)
});

test("only Save remains", () => {
  assert.match(html, /id="save"/);
  assert.doesNotMatch(html, /id="syncNow"/, "the extra button could only fail");
  assert.doesNotMatch(page, /syncNow/);
});

test("save verifies the connection before storing anything", () => {
  const handler = page.slice(page.indexOf('document.getElementById("save")'));
  assert.match(handler, /saveSyncSettings/);
  assert.match(handler, /if \(!result\.saved\)/);
  // The switch rolls back, and refresh() is not called on failure so the
  // rollback is not overwritten by the stored value.
  assert.match(handler, /enabledEl\.checked = false/);
  assert.match(handler, /syncEnabledChanged\(\)/);
  const failure = handler.slice(handler.indexOf("!result.saved"));
  assert.doesNotMatch(failure.slice(0, failure.indexOf("return")), /await refresh\(\)/);
});

test("the worker verifies enabled configurations and refuses bad ones", () => {
  const bg = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
  assert.match(bg, /const check = await verifySettings\(settings\)/);
  assert.match(bg, /if \(!check\.ok\) return \{ saved: false/);
  // A disabled configuration is stored without a round trip.
  assert.match(bg, /if \(!settings\.enabled\) \{[\s\S]{0,120}return \{ saved: true, verified: false \}/);
});

test("the probe is a one-object listing, like the native client", () => {
  // A HEAD on an invented key also returns 404, so it cannot tell bad
  // credentials from an empty bucket.
  assert.match(s3, /async testConnection\(\)/);
  const body = s3.slice(s3.indexOf("async testConnection()"));
  assert.match(body.slice(0, 600), /\["list-type", "2"\], \["max-keys", "1"\]/);
  assert.match(body.slice(0, 600), /prefix/);
});

test("failures are explained in terms a reader can act on", () => {
  assert.match(store, /Access denied \(HTTP/);
  assert.match(store, /Bucket or prefix not found/);
  assert.match(store, /CORS policy/);
});

test("the wordbook hides Sync unless the configuration is complete", () => {
  const page = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
  // A stale `enabled: true` from before Save verified the bucket must not show
  // a button that can only report "Not configured".
  const fn = page.slice(page.indexOf("async function refreshSyncButton()"));
  const body = fn.slice(0, fn.indexOf("\n}"));
  assert.match(body, /settings\.enabled/);
  for (const field of ["endpoint", "bucket", "accessKey", "secretKey"]) {
    assert.match(body, new RegExp(`settings\\.${field}`), `${field} must be required`);
  }
  assert.match(body, /button\.hidden = !configured/);
});

test("hidden wins over the header's flex layout", () => {
  // The attribute alone lost to display rules, which is why the button kept
  // showing after the flag said it should be hidden.
  const book = fs.readFileSync(path.join(SRC, "wordbook.html"), "utf8");
  assert.ok(
    book.includes("[hidden] { display: none !important; }"),
    "a global [hidden] rule must exist so display declarations cannot win",
  );
});

test("a stale enabled flag is shown as off in settings", () => {
  const page = fs.readFileSync(path.join(SRC, "options.js"), "utf8");
  const fn = page.slice(page.indexOf("function fillForm("));
  const body = fn.slice(0, fn.indexOf("\n}"));
  assert.match(body, /const complete = Boolean\(/);
  assert.match(body, /enabledEl\.checked = Boolean\(settings\.enabled\) && complete/);
});
