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
