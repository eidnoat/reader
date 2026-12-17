// Sort menu labels must agree across every platform.
//
// The menu was narrowed from "Collection Time" / "Alphabetical (A–Z)" to
// "Time" / "A–Z" everywhere at once, because the wide labels made the popup
// oversized on both the phone and the browser. A platform left behind would be
// visible immediately, so the four string files are compared here.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const REPO = path.join(import.meta.dirname, "..", "..");

function appleStrings(rel) {
  const text = fs.readFileSync(path.join(REPO, rel), "utf8");
  const out = {};
  for (const m of text.matchAll(/^"([^"]+)"\s*=\s*"([^"]*)";/gm)) out[m[1]] = m[2];
  return out;
}

function androidStrings(rel) {
  const text = fs.readFileSync(path.join(REPO, rel), "utf8");
  const out = {};
  for (const m of text.matchAll(/<string name="([^"]+)">([^<]*)<\/string>/g)) out[m[1]] = m[2];
  return out;
}

function webStrings() {
  const html = fs.readFileSync(path.join(REPO, "extension/src/wordbook.html"), "utf8");
  const menu = html.slice(html.indexOf('id="sortMenu"'));
  const labels = [...menu.matchAll(/data-sort="([^"]+)"[^>]*>([\s\S]*?)<\/button>/g)].map((m) =>
    m[2].replace(/<[^>]+>/g, "").replace("\u2713", "").trim(),
  );
  return { recent: labels[0], alpha: labels[1] };
}

const APPLE_EN = appleStrings("apple/Shared/Resources/en.lproj/Localizable.strings");
const APPLE_ZH = appleStrings("apple/Shared/Resources/zh-Hans.lproj/Localizable.strings");
const ANDROID_EN = androidStrings("android/app/src/main/res/values/strings.xml");
const ANDROID_ZH = androidStrings("android/app/src/main/res/values-zh/strings.xml");
const WEB = webStrings();

test("both platforms keep the shortened menu labels", () => {
  assert.equal(APPLE_EN.vocab_sort_recent_long, "Time");
  assert.equal(APPLE_EN.vocab_sort_alpha_long, "A–Z");
  assert.equal(ANDROID_EN.vocab_sort_recent_long, "Time");
  assert.equal(ANDROID_EN.vocab_sort_alpha_long, "A–Z");
});

test("Chinese uses the agreed short forms", () => {
  assert.equal(APPLE_ZH.vocab_sort_recent_long, "时间");
  assert.equal(APPLE_ZH.vocab_sort_alpha_long, "A–Z");
  assert.equal(ANDROID_ZH.vocab_sort_recent_long, "时间");
  assert.equal(ANDROID_ZH.vocab_sort_alpha_long, "A–Z");
});

test("the browser shows the same English labels", () => {
  assert.equal(WEB.recent, "Time");
  assert.equal(WEB.alpha, "A–Z");
});

test("every platform keeps the long form for tooltips and accessibility", () => {
  // Shortening the visible labels must not shorten what a screen reader says.
  for (const [name, table] of [
    ["apple en", APPLE_EN],
    ["apple zh", APPLE_ZH],
    ["android en", ANDROID_EN],
    ["android zh", ANDROID_ZH],
  ]) {
    const tip = table.vocab_sort_recent_tip || "";
    assert.ok(tip.length > 4, `${name} needs a descriptive recent tip`);
    assert.notEqual(tip, "Time", `${name} tip must not be the short label`);
    assert.notEqual(tip, "时间", `${name} tip must not be the short label`);
    assert.ok(table.vocab_sort_alpha_tip, `${name} needs an alpha tip`);
  }
});

test("no duplicate keys were introduced", () => {
  for (const rel of [
    "apple/Shared/Resources/en.lproj/Localizable.strings",
    "apple/Shared/Resources/zh-Hans.lproj/Localizable.strings",
  ]) {
    const text = fs.readFileSync(path.join(REPO, rel), "utf8");
    const keys = [...text.matchAll(/^"([^"]+)"\s*=/gm)].map((m) => m[1]);
    assert.equal(new Set(keys).size, keys.length, `${rel} has duplicate keys`);
  }
  for (const rel of [
    "android/app/src/main/res/values/strings.xml",
    "android/app/src/main/res/values-zh/strings.xml",
  ]) {
    const text = fs.readFileSync(path.join(REPO, rel), "utf8");
    const keys = [...text.matchAll(/<string name="([^"]+)">/g)].map((m) => m[1]);
    assert.equal(new Set(keys).size, keys.length, `${rel} has duplicate keys`);
  }
});
