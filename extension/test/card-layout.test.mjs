// Layout invariants for the word card.
//
// Reported bug: after collecting, the delete icon sat past the panel edge --
// a long lemma plus a phonetic plus four icon buttons do not fit on one row.
// These assert the CSS carries the rules that make that impossible, since the
// real fix is layout behaviour rather than a number.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const source = fs.readFileSync(path.join(SRC, "wordcard.js"), "utf8");
const css = source.match(/const CARD_CSS = `([\s\S]*?)`;/)[1];

/** Body of a rule by selector, whitespace-normalised. */
function rule(selector) {
  const escaped = selector.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const match = css.match(new RegExp(`${escaped}\\s*\\{([^}]*)\\}`));
  return match ? match[1].replace(/\s+/g, " ") : "";
}

test("the header wraps instead of overflowing", () => {
  // Without this the icon row is pushed outside the panel on long lemmas.
  assert.match(rule(".head"), /flex-wrap: wrap/);
});

test("the icon row never shrinks or wraps internally", () => {
  const actions = rule(".actions");
  assert.match(actions, /flex: 0 0 auto/, "icons must keep their size");
  assert.match(actions, /margin-left: auto/, "icons stay right-aligned");
});

test("long text can break rather than push the icons out", () => {
  assert.match(rule(".lemma"), /overflow-wrap: anywhere/);
  assert.match(rule(".phonetic"), /overflow-wrap: anywhere/);
  assert.match(rule(".lemma"), /min-width: 0/);
});

test("the panel is responsive and never wider than the viewport", () => {
  const panel = rule(".panel");
  assert.match(panel, /width: min\(380px, calc\(100vw - 24px\)\)/);
});

test("positioning uses the same width as the stylesheet", () => {
  // A hardcoded 340 here while the CSS said min(380px, ...) would clamp the
  // panel to the wrong edge.
  const source2 = source;
  assert.match(source2, /const width = Math\.min\(380, window\.innerWidth - 24\)/);
  assert.doesNotMatch(source2, /const width = 340/);
});

test("the marquee pass survives the card being dismissed first", () => {
  // `hideCard()` nulls `panel`; the animation frame used to read it afterwards
  // and threw "Cannot read properties of null (reading 'querySelectorAll')" on
  // every close.
  const source2 = source;
  assert.match(source2, /if \(!root \|\| !root\.isConnected\) return;/);
  assert.match(source2, /const card = panel;[\s\S]{0,80}requestAnimationFrame\(\(\) => activateMarquees\(card\)\)/);
});
