// Header layout of the word card, following the native one.
//
// The reader puts the lemma alone on the first line with speak and collect
// beside it, the phonetic on its own line below, and the whole-word actions
// (mastered, delete) on the right. The browser previously had all of them on one
// row, which pushed the icons outside the panel for any long word.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const source = fs.readFileSync(path.join(SRC, "wordcard.js"), "utf8");
const css = source.match(/const CARD_CSS = `([\s\S]*?)`;/)[1];

/** Declarations of a rule by selector, whitespace-normalised. */
function rule(selector) {
  const escaped = selector.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const match = css.match(new RegExp(`(?:^|\\n)${escaped}\\s*\\{([^}]*)\\}`));
  if (!match) return null;
  const out = {};
  // Comments inside the block would otherwise be parsed as declarations.
  const body = match[1].replace(/\/\*[\s\S]*?\*\//g, "");
  for (const line of body.split(";")) {
    const idx = line.indexOf(":");
    if (idx < 0) continue;
    out[line.slice(0, idx).trim()] = line.slice(idx + 1).replace(/\s+/g, " ").trim();
  }
  return out;
}

test("the lemma and phonetic occupy separate rows", () => {
  // Both were siblings in one flex row, so the phonetic stole width from the
  // icons.
  assert.ok(rule(".title-row"), "lemma row needed");
  assert.ok(rule(".phonetic-row"), "phonetic needs its own row");
  assert.equal(rule(".head-main")["flex-direction"], "column", "left side stacks");
  assert.match(rule(".phonetic-row")["margin-top"], /\d+px/, "small gap under the lemma");
});

test("speak and collect sit beside the lemma", () => {
  const titleRow = rule(".title-row");
  assert.equal(titleRow.display, "flex");
  const titleActions = rule(".title-actions");
  assert.ok(titleActions, "title actions row needed");
  assert.equal(titleActions["flex"], "0 0 auto", "icons keep their size");
  // They are rendered inside the title row, not in the word-actions row.
  const titleBlock = source.slice(source.indexOf('const titleActions'), source.indexOf("titleRow.append(titleActions)"));
  assert.match(titleBlock, /speak/);
  assert.match(titleBlock, /star/);
});

test("mastered and delete stay on the right of the header", () => {
  const wordActions = rule(".word-actions");
  assert.equal(wordActions["margin-left"], "auto", "pinned right");
  assert.equal(wordActions["flex"], "0 0 auto");
  const block = source.slice(source.indexOf("const wordActions"), source.indexOf("head.append(wordActions)"));
  assert.match(block, /mastered/);
  assert.match(block, /removeAll/);
});

test("the phonetic carries the small wave glyph", () => {
  const block = source.slice(source.indexOf("const phoneticRow"), source.indexOf("headMain.append(phoneticRow)"));
  assert.match(block, /class.*wave|"wave"/, "wave icon before the phonetic");
  assert.match(block, /`\/\$\{state\.phonetic\}\/`/, "wrapped in slashes");
});

test("a long lemma can break instead of pushing the icons out", () => {
  assert.match(rule(".lemma")["overflow-wrap"], /anywhere/);
  assert.equal(rule(".lemma")["min-width"], "0");
});

test("the panel never exceeds the viewport", () => {
  assert.match(rule(".panel").width, /min\(380px, calc\(100vw - 24px\)\)/);
  assert.match(source, /const width = Math\.min\(380, window\.innerWidth - 24\)/);
});

test("the card flips above the word instead of running past the viewport", () => {
  const start = source.indexOf("function positionPanel(rect)");
  const end = source.indexOf("\nfunction showCard(", start);
  const body = source.slice(start, end);
  assert.match(body, /window\.innerHeight/, "uses the viewport height");
  assert.match(body, /spaceBelow/, "measures room below the word");
  assert.match(body, /spaceAbove/, "measures room above the word");
  assert.match(body, /rect\.top - margin -/, "can place the panel above the word");
  assert.match(body, /panel\.style\.maxHeight/, "caps the panel when neither side fits");
});

test("the marquee pass survives the card being dismissed first", () => {
  assert.match(source, /if \(!root \|\| !root\.isConnected\) return;/);
  assert.match(source, /const card = panel;[\s\S]{0,80}requestAnimationFrame\(\(\) => activateMarquees\(card\)\)/);
});

test("the card has no footer link", () => {
  // The toolbar icon is the way into the book; a second link inside the card
  // only added a row of chrome under every lookup.
  assert.ok(!source.includes("Open vocabulary book"), "footer link removed");
  assert.ok(!source.includes("onOpenWordbook"), "callback removed");
  assert.ok(!/\n\.footer\s*\{/.test(css), "footer styles removed");
});

test("sources are separated by spacing, not rules", () => {
  const src = rule(".source");
  assert.ok(src, ".source rule needed");
  assert.equal(src["border-top"], undefined, "no separator line");
  assert.match(src.padding, /^\d+px 0$/);
});

test("the toolbar icon still opens the book", () => {
  const bg = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
  assert.match(bg, /chrome\.action\.onClicked\.addListener/);
  assert.match(bg, /getURL\("src\/wordbook\.html"\)/);
});

test("header icons are borderless, like the native card", () => {
  // Four bordered pills competed with the word itself. The reader renders bare
  // glyphs: muted until active, accent when collected, green when mastered.
  const bareRule = rule("button.bare");
  assert.ok(bareRule, "button.bare rule needed");
  assert.equal(bareRule.border, "none");
  assert.equal(bareRule.background, "none");
  assert.match(rule('button.bare[data-on="true"]').color, /#e0a53a/, "collected uses the accent");
  assert.match(rule("button.bare.mastered[data-on=\"true\"]").color, /#2f9e44/, "mastered is green");
  assert.match(rule("button.bare.danger").color, /#d9534f/, "delete is red");

  // Every header control is a bare icon button.
  const bare = [...source.matchAll(/el\("button", "bare([^"]*)"/g)].map((m) => m[1].trim());
  assert.ok(bare.length >= 4, `expected four bare buttons, found ${bare.length}`);
  assert.ok(bare.includes("mastered"), "mastered keeps its own class");
  assert.ok(bare.includes("danger"), "delete keeps its own class");
});

test("Removing a single source uses a red trash icon", () => {
  // Strip comments first: the note explaining the change mentions the old label.
  const code = source.replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
  assert.ok(!code.includes('"Remove"'), "the text button is gone");
  const block = source.slice(source.indexOf("const remove = el("));
  assert.match(block.slice(0, 200), /bare danger/, "same styling as the others");
  assert.match(block.slice(0, 200), /icon\("trash"\)/, "trash icon");
  assert.match(block.slice(0, 300), /aria-label/, "icon-only buttons need a label");
});

test("the book page matches the card's icon treatment", () => {
  const html = fs.readFileSync(path.join(SRC, "wordbook.html"), "utf8");
  const page = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
  assert.match(html, /button\.bare \{/);
  // Same icon set, imported rather than duplicated.
  assert.match(page, /import \{ icon \} from "\.\/icons\.page\.js"/);
  assert.match(page, /actionButton\(icon\("trash"\)/);
  assert.match(page, /actionButton\(icon\("speaker"\)/);
});

test("the card stylesheet contains no stray backtick", () => {
  // CARD_CSS is a template literal; a backtick inside a CSS comment ends it
  // early and the rest of the file is parsed as JavaScript.
  const literal = source.match(/const CARD_CSS = `([\s\S]*?)`;/);
  assert.ok(literal, "CARD_CSS must be a complete template literal");
  assert.ok(!literal[1].includes("`"), "a backtick inside CARD_CSS breaks the template");
});
