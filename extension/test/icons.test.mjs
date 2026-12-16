// Icons are real SVG, not text glyphs.
//
// The card used "\\u266a" for the speaker and emoji for delete, which rendered
// as a music note and as a coloured emoji -- nothing like the reader's SF
// Symbols. They are now paths built with createElementNS, and this checks the
// node tree actually lands in the SVG namespace: markup parsed into an SVG
// element can end up HTML-namespaced and paint nothing, which is exactly how
// the first attempt failed.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const SRC = path.join(import.meta.dirname, "..", "src");
const SVG_NS = "http://www.w3.org/2000/svg";

function node(tag, ns) {
  return {
    tagName: tag,
    namespaceURI: ns,
    attrs: {},
    children: [],
    style: {},
    setAttribute(k, v) {
      this.attrs[k] = v;
    },
    append(child) {
      this.children.push(child);
    },
  };
}

function loadIcons() {
  const source = fs.readFileSync(path.join(SRC, "icons.js"), "utf8");
  const sandbox = {
    document: {
      createElementNS: (ns, tag) => node(tag, ns),
      createElement: (tag) => node(tag, null),
    },
  };
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox, { filename: "icons.js" });
  return sandbox.ReaderVocabIcons.icon;
}

const icon = loadIcons();
const NAMES = [
  "speaker",
  "waveform",
  "star",
  "starFilled",
  "checkCircle",
  "checkCircleFilled",
  "trash",
];

test("every icon builds an SVG element with paths", () => {
  for (const name of NAMES) {
    const svg = icon(name);
    assert.equal(svg.tagName, "svg", name);
    assert.equal(svg.namespaceURI, SVG_NS, `${name} must be in the SVG namespace`);
    assert.ok(svg.children.length >= 1, `${name} needs at least one path`);
  }
});

test("paths are in the SVG namespace too", () => {
  // This is the part that silently produced blank icons before.
  for (const name of NAMES) {
    for (const path of icon(name).children) {
      assert.equal(path.namespaceURI, SVG_NS, `${name} child is not SVG`);
      assert.ok(path.attrs.d, `${name} child has no path data`);
    }
  }
});

test("icons inherit the current colour", () => {
  const speaker = icon("speaker");
  assert.equal(speaker.children[0].attrs.stroke, "currentColor");
  const filled = icon("checkCircleFilled");
  assert.equal(filled.children[0].attrs.fill, "currentColor", "filled disc uses the same colour");
});

test("no emoji or text glyph remains for the icon buttons", () => {
  for (const file of ["wordcard.js", "wordbook-page.js"]) {
    const text = fs.readFileSync(path.join(SRC, file), "utf8");
    const code = text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
    assert.ok(!/["']\\u\{1f5d1\}["']/.test(code), `${file} still has the emoji trash`);
    assert.ok(!/["']\u{1f50a}["']/u.test(code), `${file} still has the emoji speaker`);
    assert.ok(!/["']\\u266a["']/.test(code), `${file} still has the note glyph`);
  }
});

test("both surfaces share one icon module", () => {
  const card = fs.readFileSync(path.join(SRC, "wordcard.js"), "utf8");
  const page = fs.readFileSync(path.join(SRC, "wordbook-page.js"), "utf8");
  assert.match(card, /const Icons = ReaderVocabIcons;/);
  assert.match(page, /import \{ icon \} from "\.\/icons\.page\.js"/);
  // icons.js must stay a classic script: an `export` there is a SyntaxError in
  // the content-script context and would abort the file.
  const iconsSource = fs.readFileSync(path.join(SRC, "icons.js"), "utf8");
  const iconsCode = iconsSource.replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
  assert.ok(!/^\s*export\s/m.test(iconsCode), "icons.js must not contain an export statement");
  // The content script list must load it before wordcard.js uses it.
  const manifest = JSON.parse(fs.readFileSync(path.join(SRC, "..", "manifest.json"), "utf8"));
  const js = manifest.content_scripts[0].js;
  assert.ok(js.indexOf("src/icons.js") < js.indexOf("src/wordcard.js"));
});
