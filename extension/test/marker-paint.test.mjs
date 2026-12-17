// The marker must look like the reader's marker.
//
// Two earlier attempts were wrong in ways that only showed on screen:
//   - `text-shadow: 0 1px 0 -0.6px` is invalid (four lengths) and was dropped
//     silently, so nothing painted at all;
//   - a full-width `currentColor` gradient painted a black underline that
//     ignored the reader's red accent and did not match its short-bar shape.
//
// The native rule lives in android/.../bridge.css. These assertions read both
// files so the two cannot drift apart again.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const REPO = path.join(import.meta.dirname, "..", "..");
const rawCss = fs.readFileSync(path.join(SRC, "content.css"), "utf8");
const content = fs.readFileSync(path.join(SRC, "content.js"), "utf8");
const bridgeCss = fs.readFileSync(
  path.join(REPO, "android/app/src/main/assets/reader_bridge/bridge.css"),
  "utf8",
);

function parseCss(text) {
  const clean = text.replace(/\/\*[\s\S]*?\*\//g, "");
  const rules = new Map();
  for (const m of clean.matchAll(/([^{}]+)\{([^}]*)\}/g)) {
    const selector = m[1].split(/\s+/).filter(Boolean).join(" ");
    const decls = {};
    for (const chunk of m[2].split(";")) {
      const idx = chunk.indexOf(":");
      if (idx < 0) continue;
      decls[chunk.slice(0, idx).trim()] = chunk.slice(idx + 1).replace(/\s+/g, " ").trim();
    }
    rules.set(selector, decls);
  }
  return rules;
}

const RULES = parseCss(rawCss);
const BRIDGE = parseCss(bridgeCss);
const rule = (selector) => RULES.get(selector) || null;

test("the bar is drawn by a pseudo-element, not by text-shadow or a background", () => {
  assert.doesNotMatch(content, /textShadow/);
  assert.ok(rule('[data-reader-vocab-mark]::after'), "needs ::after");
  const after = rule('[data-reader-vocab-mark]::after');
  assert.equal(after["content"], '""');
  assert.equal(after["position"], "absolute");
  assert.equal(after["left"], "50%");
  assert.equal(after["transform"], "translateX(-50%)", "centred under the word");
  assert.equal(after.height, "2.5px");
  assert.equal(after["border-radius"], "1.5px");
});

test("the bar uses the reader's red accent, not currentColor", () => {
  const base = rule("[data-reader-vocab-mark]");
  assert.match(base["--vocab-dot"], /rgba\(220, 38, 38, 0\.88\)/);
  // currentColor would inherit the page's text colour and look wrong.
  assert.doesNotMatch(rawCss, /--vocab-dot:\s*currentColor/);
});

test("dark pages lighten the accent like the reader does", () => {
  // bridge.css overrides --vocab-dot to rgba(248, 113, 113, .95) in dark mode.
  assert.match(bridgeCss, /rgba\(248, 113, 113, 0\.95\)/);
  assert.match(rawCss, /rgba\(248, 113, 113, 0\.95\)/);
  assert.match(rawCss, /prefers-color-scheme:\s*dark/);
});

test("bar widths match the native renderer exactly", () => {
  // Short centred bars, not a full-width underline.
  const expected = { 1: "min(100%, 8px)", 2: "min(100%, 17px)", 3: "min(100%, 26px)" };
  for (const [depth, width] of Object.entries(expected)) {
    const ours = rule(`[data-reader-vocab-mark][data-depth="${depth}"]::after`);
    assert.ok(ours, `depth ${depth} needs a rule`);
    assert.equal(ours.width, width, `depth ${depth} width`);
    const native = BRIDGE.get(`mark.reader-vocab.vocab-d${depth}::after`);
    assert.ok(native, "native rule should exist");
    assert.equal(native.width, width, `native depth ${depth} width changed`);
  }
});

test("multiple bars sit side by side, like the reader", () => {
  const two = rule('[data-reader-vocab-mark][data-depth="2"]::after');
  const gradients = two["background-image"].split("linear-gradient").length - 1;
  assert.equal(gradients, 2);
  assert.equal(two["background-size"], "42% 2.5px");
  assert.equal(two["background-position"], "0 center, 100% center");

  const three = rule('[data-reader-vocab-mark][data-depth="3"]::after');
  const g3 = three["background-image"].split("linear-gradient").length - 1;
  assert.equal(g3, 3);
  assert.equal(three["background-size"], "28% 2.5px");
  assert.equal(three["background-position"], "0 center, 50% center, 100% center");
});

test("every depth written by content.js has a rule", () => {
  assert.match(content, /Math\.min\(3, Math\.max\(1, info\.count\)\)/);
  for (const depth of [1, 2, 3]) {
    assert.ok(rule(`[data-reader-vocab-mark][data-depth="${depth}"]::after`));
  }
});

test("no inline marker styling remains in content.js", () => {
  const wrapWord = content.slice(content.indexOf("function wrapWord("));
  const body = wrapWord.slice(0, wrapWord.indexOf("\n}"));
  assert.doesNotMatch(body, /\.style\./, "the stylesheet owns the appearance");
});

test("no invalid multi-length text-shadow remains anywhere", () => {
  const strip = (t) => t.replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
  const offenders = [...strip(`${rawCss}\n${content}`).matchAll(/text-?shadow\s*:\s*([^;"'`]+)/gi)].filter(
    (m) => m[1].trim().split(/\s+/).filter((t) => /^-?[\d.]+(px|em|rem)?$/.test(t)).length > 3,
  );
  assert.deepEqual(offenders.map((m) => m[0]), []);
});

test("markers skip editable, form and foreign-namespace regions", () => {
  assert.match(content, /tag === "SELECT"/);
  assert.match(content, /isContentEditable/);
  assert.match(content, /namespaceURI/);
  const page = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
  assert.doesNotMatch(page, /detailEl\.innerHTML\s*=/);
});

test("marker wrapping runs backwards so multiple hits in one text node survive", () => {
  // A forward pass splits the shared text node on the first wrap and makes all
  // later offsets invalid, which left some occurrences of a collected word
  // unmarked.
  assert.equal((content.match(/for \(let i = hits\.length - 1; i >= 0; i -= 1\)/g) || []).length, 2);
  assert.doesNotMatch(content, /for \(const hit of hits\)/);
});
