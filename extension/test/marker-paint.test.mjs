// How the marker bars are painted.
//
// The bars never appeared. The DOM was correct -- the span was wrapped and had
// the right data-depth -- but the style was set with
//
//     text-shadow: 0 1px 0 -0.6px currentColor
//
// Four lengths is box-shadow syntax. text-shadow allows three (x, y, blur), so
// the declaration was invalid and the browser dropped it without complaint. And
// even valid text-shadow repeats glyphs; it cannot draw a bar. Both halves of
// that are asserted here so the approach cannot silently regress.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const rawCss = fs.readFileSync(path.join(SRC, "content.css"), "utf8");
const content = fs.readFileSync(path.join(SRC, "content.js"), "utf8");

/**
 * Parsed CSS rules: selector-list (normalised) -> declarations.
 *
 * Comments are stripped first, otherwise the documentation above the rules is
 * scanned as if it were CSS.
 */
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

/** Declarations for an exact selector list. */
function declarations(selector) {
  return RULES.get(selector) || null;
}

test("bars are drawn with background gradients, not text-shadow", () => {
  assert.doesNotMatch(content, /textShadow/, "text-shadow cannot draw a bar and had invalid syntax");
  for (const depth of ["1", "2", "3"]) {
    const rule = declarations(`[data-reader-vocab-mark][data-depth="${depth}"]`);
    assert.ok(rule, `depth ${depth} needs a rule`);
    assert.match(rule["background-image"], /linear-gradient/, `depth ${depth} uses a gradient`);
  }
});

test("the number of gradients matches the number of bars", () => {
  for (const depth of [1, 2, 3]) {
    const rule = declarations(`[data-reader-vocab-mark][data-depth="${depth}"]`);
    const gradients = rule["background-image"].split("linear-gradient").length - 1;
    const sizes = rule["background-size"].split(",").length;
    const positions = rule["background-position"].split(",").length;
    assert.equal(gradients, depth, `depth ${depth} draws ${depth} bars`);
    assert.equal(sizes, depth);
    assert.equal(positions, depth);
  }
});

test("the last bar sits on the baseline and the rest stack upwards", () => {
  const rule = declarations('[data-reader-vocab-mark][data-depth="3"]');
  const positions = rule["background-position"].split(",").map((p) => p.trim());
  assert.equal(positions[0], "0 100%", "first bar at the bottom edge");
  assert.match(positions[1], /calc\(100% - \d+px\)/);
  assert.match(positions[2], /calc\(100% - \d+px\)/);
});

test("bars survive a word that wraps across lines", () => {
  const base = declarations("[data-reader-vocab-mark]");
  assert.equal(base["box-decoration-break"], "clone");
  assert.equal(base["-webkit-box-decoration-break"], "clone");
  assert.equal(base["background-repeat"], "no-repeat");
});

test("the marker keeps the page's own text styling", () => {
  const base = declarations("[data-reader-vocab-mark]");
  assert.equal(base["text-decoration"], "none");
});

test("every data-depth written by content.js has a rule", () => {
  // content.js clamps with Math.min(3, Math.max(1, count)).
  assert.match(content, /Math\.min\(3, Math\.max\(1, info\.count\)\)/);
  for (const depth of [1, 2, 3]) {
    assert.ok(
      declarations(`[data-reader-vocab-mark][data-depth="${depth}"]`),
      `depth ${depth} is reachable from content.js but has no rule`,
    );
  }
});

test("no invalid multi-length text-shadow remains anywhere", () => {
  // A 4-length shadow (x y blur spread) is box-shadow syntax and invalid here.
  // Comments explain the old bug and are stripped first so they are not scanned.
  const strip = (text) => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
  const offenders = [...strip(`${rawCss}\n${content}`).matchAll(/text-?shadow\s*:\s*([^;"'`]+)/gi)].filter(
    (m) => m[1].trim().split(/\s+/).filter((t) => /^-?[\d.]+(px|em|rem)?$/.test(t)).length > 3,
  );
  assert.deepEqual(offenders.map((m) => m[0]), []);
});
