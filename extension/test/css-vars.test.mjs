// Every CSS variable a page uses must be defined on that page.
//
// The sync switch rendered as plain text because its track used
// var(--border-strong), which the settings dialog page never defined -- the
// value was copied from wordbook.html, which does. An undefined variable makes the whole
// declaration invalid, so the element paints as if the rule were absent.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");

/** CSS text of a page's <style> blocks, plus any linked stylesheet. */
function pageCss(file) {
  const html = fs.readFileSync(path.join(SRC, file), "utf8");
  const blocks = [...html.matchAll(/<style>([\s\S]*?)<\/style>/g)].map((m) => m[1]);
  // The word card keeps its CSS in JS.
  const extra = file === "wordcard.js"
    ? [fs.readFileSync(path.join(SRC, file), "utf8").match(/const CARD_CSS = `([\s\S]*?)`;/)[1]]
    : [];
  if (file.endsWith(".css")) return fs.readFileSync(path.join(SRC, file), "utf8");
  return [...blocks, ...extra].join("\n");
}

/** Variables assigned at runtime by JS, so a missing CSS definition is expected. */
const RUNTIME_VARS = new Set(["marquee-duration", "marquee-distance"]);

function usedVars(css) {
  const used = new Set();
  // Only the variable named first counts; a name that appears solely as a
  // fallback (`var(--a, var(--b))`) is optional by definition.
  for (const m of css.matchAll(/var\(\s*--([\w-]+)\s*(,|\))/g)) {
    if (m[2] === ")") used.add(m[1]);
  }
  return used;
}

function definedVars(css) {
  const defined = new Set();
  for (const m of css.matchAll(/--([\w-]+)\s*:/g)) defined.add(m[1]);
  return defined;
}

for (const file of ["wordbook.html", "wordcard.js"]) {
  test(`${file} defines every custom property it uses`, () => {
    const css = pageCss(file);
    const used = usedVars(css);
    const defined = definedVars(css);
    const missing = [...used].filter(
      (name) => !defined.has(name) && !RUNTIME_VARS.has(name),
    );
    assert.deepEqual(missing, [], `${file} uses undefined variables: ${missing.join(", ")}`);
  });
}

test("the switch track is visible in both themes", () => {
  const css = pageCss("wordbook.html");
  // Either a defined variable or an explicit fallback; transparent was the bug.
  const track = css.match(/\.switch \.track \{([^}]*)\}/)[1];
  assert.match(track, /background:\s*var\(--border-strong,\s*var\(--border\)\)/);
  assert.match(css, /\.switch input:checked \+ \.track \{ background: var\(--accent\)/);
});
