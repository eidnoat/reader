// Structure of the vocabulary page's controls.
//
// The page started with a wide "Sort | Recent A–Z" segmented row that pushed
// the list down and read as a second filter. The native vocabulary screen uses
// a single icon button with a menu, so the browser matches it: one row for
// filter + sort, and the sort rules live in a popup that shows which is active.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const html = fs.readFileSync(path.join(SRC, "wordbook.html"), "utf8");
const page = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");

test("filter and sort share a single row", () => {
  assert.ok(html.includes('class="filter-row"'));
  // The old stacked layout is gone.
  assert.doesNotMatch(html, /class="sort-row"/);
  assert.doesNotMatch(html, /class="sort-label"/);
  const row = html.slice(html.indexOf('class="filter-row"'));
  const end = row.indexOf("</div>\n          </div>");
  assert.ok(row.slice(0, end).includes("statusFilter"), "filter lives in the row");
  assert.ok(row.slice(0, end).includes("sortButton"), "sort lives in the row");
});

test("sort is a single icon button that opens a menu", () => {
  assert.match(html, /id="sortButton"[\s\S]{0,240}aria-haspopup="menu"/);
  assert.match(html, /id="sortButton"[\s\S]{0,260}aria-expanded="false"/);
  assert.match(html, /id="sortMenu"[^>]*role="menu"[^>]*hidden/);
});

test("the menu offers exactly the two native rules", () => {
  const menu = html.slice(html.indexOf('id="sortMenu"'));
  const items = [...menu.matchAll(/data-sort="([^"]+)"[^>]*>([\s\S]*?)<\/button>/g)];
  // The check mark lives inside the button as a reserved-width span; drop the
  // glyph so only the label text is compared.
  const labels = items.map((m) =>
    m[2].replace(/<[^>]+>/g, "").replace("\u2713", "").trim(),
  );
  // Short labels, matching the native builds after the same change.
  assert.deepEqual(labels, ["Time", "A–Z"]);
  assert.deepEqual(
    items.map((m) => m[1]),
    ["recent", "az"],
  );
});

test("menu items carry a checked state, hidden when inactive", () => {
  // A reserved 12px slot keeps the two labels aligned regardless of which is on.
  assert.match(html, /data-sort="recent"[^>]*aria-checked="true"/);
  assert.match(html, /data-sort="az"[^>]*aria-checked="false"/);
  assert.match(html, /aria-checked="false"\]\s*\.check\s*\{\s*visibility:\s*hidden/);
});

test("opening, choosing and dismissing the menu are wired", () => {
  assert.match(page, /sortButton"\)\.addEventListener\("click"/);
  assert.match(page, /sortMenu"\)\.addEventListener\("click"/);
  assert.match(page, /setSortMenuOpen\(false\)/, "choosing closes the menu");
  assert.match(page, /key === "Escape"[\s\S]{0,80}setSortMenuOpen\(false\)/);
  // Outside clicks close it too, except on the control itself.
  assert.match(page, /event\.target\.closest\("\.sort-wrap"\)/);
});

test("the chosen rule still persists", () => {
  assert.match(page, /wordbookSort: state\.sort/);
});

test("the tooltip still spells out the current rule", () => {
  // The labels are terse now, so the button carries the explicit wording -- the
  // same split the native builds use (short menu text, longer help text).
  assert.match(page, /Sort alphabetically \(A–Z\)/);
  assert.match(page, /Sort by collection time/);
  assert.match(page, /stored\.wordbookSort/);
});

// ---- detail header parity with the card -----------------------------------

test("the book's detail header uses the card's structure", async () => {
  const page = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
  const css = fs.readFileSync(path.join(SRC, "wordbook.html"), "utf8");
  // Left column stacks lemma over phonetic; actions sit right.
  assert.match(css, /\.head-main \{ display: flex; flex-direction: column/);
  assert.match(css, /\.phonetic-row \{/);
  assert.match(css, /\.title-actions \{/);
  assert.match(css, /\.detail-actions \{ margin-left: auto/);
});

test("speak sits beside the lemma, not in the corner", () => {
  const page = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
  const titleBlock = page.slice(page.indexOf("const titleActions"));
  const rowAppend = titleBlock.slice(0, titleBlock.indexOf("headMain.append(titleRow)"));
  assert.match(rowAppend, /icon\("speaker"\)/, "speak belongs to the title row");

  const actionsBlock = page.slice(page.indexOf("actions.append("));
  const firstActions = actionsBlock.slice(0, actionsBlock.indexOf("head.append(actions)"));
  assert.doesNotMatch(firstActions, /icon\("speaker"\)/, "speak must not repeat on the right");
});

test("the phonetic uses the waveform glyph, like the reader", () => {
  for (const file of ["wordcard.js", "wordbook-page.js"]) {
    const text = fs.readFileSync(path.join(SRC, file), "utf8");
    assert.match(text, /icon\("waveform"\)/, `${file} should use waveform, not a speaker`);
  }
});

test("the citation baseline-aligns the domain and the title", () => {
  // Both are 12px, but the domain is bold; `align-items: center` left the two at
  // different heights, which is visible at this size.
  for (const file of ["wordbook.html", "wordcard.js"]) {
    const text = fs.readFileSync(path.join(SRC, file), "utf8");
    const rule = text.match(/\.citation\s*\{([^}]*)\}/);
    assert.ok(rule, `${file} needs a .citation rule`);
    const body = rule[1].replace(/\/\*[\s\S]*?\*\//g, "").replace(/\s+/g, " ");
    assert.match(body, /align-items: baseline/, `${file} must baseline-align`);
    assert.doesNotMatch(body, /align-items: center/, `${file} still centres the row`);
  }
});

test("the scrolling title stays transformable and baseline-aligned", () => {
  for (const file of ["wordbook.html", "wordcard.js"]) {
    const text = fs.readFileSync(path.join(SRC, file), "utf8");
    const rule = text.match(/\.marquee > span\s*\{([^}]*)\}/);
    assert.ok(rule, `${file} needs a .marquee > span rule`);
    const body = rule[1].replace(/\/\*[\s\S]*?\*\//g, "").replace(/\s+/g, " ");
    // A `transform` needs inline-block; baseline keeps it level with the domain.
    assert.match(body, /display: inline-block/, `${file}: transform needs inline-block`);
    assert.match(body, /vertical-align: baseline/, `${file}: needs baseline`);
  }
});

test("the trailing icon opts out of baseline alignment", () => {
  const html = fs.readFileSync(path.join(SRC, "wordbook.html"), "utf8");
  const rule = html.match(/\.citation button\s*\{([^}]*)\}/);
  assert.ok(rule);
  assert.match(rule[1].replace(/\s+/g, " "), /align-self: center/);
});

test("the detail column is width-constrained and centred", () => {
  // Stretched across a wide window, sentences and source rows were hard to
  // follow and the header's actions drifted away from the word.
  const rule = html.match(/\.detail-body \{([^}]*)\}/);
  assert.ok(rule, "a .detail-body rule is required");
  const body = rule[1].replace(/\s+/g, " ");
  assert.match(body, /max-width: 760px/);
  assert.match(body, /margin: 0 auto/, "centred in the remaining space");
  assert.match(html, /<div class="detail-body" id="detailBody">/);
  assert.match(page, /const detailEl = el\("detailBody"\)/);
});

test("the list mastered marker matches the detail check icon", () => {
  // Both use the same filled green check instead of a text badge on the left
  // and an icon button on the right.
  assert.doesNotMatch(html, /\.badge\s*\{/);
  assert.match(html, /\.mastered-mark\s*\{[^}]*color:\s*var\(--ok\)/);
  const marker = page.slice(page.indexOf('mark.className = "mastered-mark"'));
  assert.match(marker.slice(0, 400), /icon\("checkCircleFilled"\)/);
  const detail = page.slice(page.indexOf("actionButton(icon(word.mastered"));
  assert.match(detail.slice(0, 120), /"checkCircleFilled"/);
});
