// Static guards for the classic content scripts.
//
// The content scripts are not modules, so a call to a helper that was renamed or
// dropped fails only at runtime, on a real page, the moment a user selects a
// word. That already happened once (`spansMultipleBlocks` / `rangeOfElement`
// survived a refactor only as call sites), so the check lives here.
//
// Rather than pattern-matching calls (which trips over CSS strings and template
// literals), the scripts are actually executed in a VM over a minimal DOM stub.
// A missing helper then surfaces as a real ReferenceError, which is exactly how
// it would fail in Chrome.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const SRC = path.join(import.meta.dirname, "..", "src");

/** Just enough DOM for the modules to initialise. */
function domStub() {
  const element = () => ({
    style: {},
    dataset: {},
    classList: { add() {}, remove() {}, contains: () => false },
    setAttribute() {},
    getAttribute: () => null,
    append() {},
    appendChild() {},
    remove() {},
    replaceChildren() {},
    addEventListener() {},
    removeEventListener() {},
    closest: () => null,
    querySelectorAll: () => [],
    isConnected: true,
    attachShadow: () => ({ append() {}, appendChild() {}, querySelectorAll: () => [] }),
    getBoundingClientRect: () => ({ left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 }),
    firstChild: null,
    parentNode: null,
    parentElement: null,
    textContent: "",
  });
  const range = () => ({
    setStart() {},
    setEnd() {},
    selectNodeContents() {},
    getBoundingClientRect: () => ({ left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 }),
    toString: () => "",
    startContainer: null,
    endContainer: null,
    startOffset: 0,
    endOffset: 0,
  });
  return {
    body: element(),
    documentElement: element(),
    createElement: element,
    createElementNS: element,
    createRange: range,
    createTreeWalker: () => ({ nextNode: () => null }),
    querySelectorAll: () => [],
    querySelector: () => null,
    getElementById: () => element(),
    addEventListener() {},
    elementFromPoint: () => null,
  };
}

function bootContentScripts() {
  const sandbox = {
    console,
    URL,
    RegExp,
    Map,
    Set,
    Object,
    Array,
    String,
    Number,
    Boolean,
    JSON,
    Math,
    Date,
    Error,
    Promise,
    parseInt,
    parseFloat,
    setTimeout,
    clearTimeout,
    location: { href: "https://example.com/a" },
    document: domStub(),
    window: {
      scrollX: 0,
      scrollY: 0,
      innerWidth: 1200,
      innerHeight: 800,
      getSelection: () => null,
      addEventListener() {},
      matchMedia: () => ({ matches: false }),
    },
    navigator: { userAgent: "node" },
    Node: { TEXT_NODE: 3 },
    NodeFilter: { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 },
    Element: class {},
    getComputedStyle: () => ({ fontSize: "16px" }),
    speechSynthesis: { cancel() {}, speak() {} },
    SpeechSynthesisUtterance: class {},
    chrome: {
      runtime: {
        onMessage: { addListener() {} },
        sendMessage: async () => ({ ok: true, result: null }),
      },
    },
    indexedDB: { open: () => ({}) },
    fetch: async () => ({ ok: false, status: 404 }),
    crypto: globalThis.crypto,
  };
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);

  // Mirrors manifest.json content_scripts[0].js. Chrome evaluates these as
  // separate scripts in ONE shared isolated world, so a top-level declaration in
  // one file is visible to (and collides with) the next. They are therefore run
  // unwrapped, in the same context -- wrapping them in an IIFE hides exactly the
  // redeclaration bug this test exists to catch.
  const order = ["icons.js", "dict.js", "locator.js", "wordcard.js", "content.js"];
  for (const file of order) {
    const full = path.join(SRC, file);
    if (!fs.existsSync(full)) {
      throw new Error(
        `${file} is missing - run extension/scripts/build.sh to generate dict-data.js`,
      );
    }
    vm.runInContext(fs.readFileSync(full, "utf8"), sandbox, { filename: file });
  }
  return sandbox;
}

test("content scripts load and initialise without a ReferenceError", () => {
  assert.doesNotThrow(() => bootContentScripts());
});

test("content scripts do not redeclare each other's top-level names", () => {
  // A duplicate `const`/`function` across content scripts is a SyntaxError that
  // aborts the offending file silently: no menu, no markers, no listeners. This
  // caught 12 collisions after the modules were split up.
  const scope = new Map();
  const collisions = [];
  for (const file of ["dict.js", "locator.js", "wordcard.js", "content.js"]) {
    const source = fs.readFileSync(path.join(SRC, file), "utf8");
    const declared = new Set();
    for (const m of source.matchAll(/^(?:async )?function\s+\*?\s*([A-Za-z_$][\w$]*)/gm)) {
      declared.add(m[1]);
    }
    for (const m of source.matchAll(/^(?:const|let|var)\s+([A-Za-z_$][\w$]*)/gm)) {
      declared.add(m[1]);
    }
    for (const m of source.matchAll(/^(?:const|let|var)\s*\{([^}]+)\}\s*=/gm)) {
      for (const part of m[1].split(",")) {
        const name = part.split(":").pop().trim();
        if (name) declared.add(name);
      }
    }
    for (const name of declared) {
      if (scope.has(name)) collisions.push(`${name} (${scope.get(name)} + ${file})`);
      else scope.set(name, file);
    }
  }
  assert.deepEqual(collisions, [], `duplicate top-level names: ${collisions.join(", ")}`);
});

test("selection helpers resolve through their namespaces", () => {
  const sandbox = bootContentScripts();
  for (const name of ["spansMultipleBlocks", "rangeOfElement", "paragraphOf", "contextFor"]) {
    assert.equal(vm.runInContext(`typeof ${name}`, sandbox), "function", `${name} missing`);
  }
  // The foreign helpers must be reachable via the namespace, not re-declared.
  assert.equal(typeof vm.runInContext("Locator.canonicalizeUrl", sandbox), "function");
  assert.equal(typeof vm.runInContext("Dict.resolveWord", sandbox), "function");
  assert.equal(typeof vm.runInContext("WordCard.showCard", sandbox), "function");
});

test("every file referenced by the manifest exists", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(SRC, "..", "manifest.json"), "utf8"));
  const referenced = [];
  if (manifest.background?.service_worker) referenced.push(manifest.background.service_worker);
  for (const cs of manifest.content_scripts || []) {
    referenced.push(...(cs.js || []), ...(cs.css || []));
  }
  if (manifest.options_ui?.page) referenced.push(manifest.options_ui.page);

  // Pages the worker opens by URL are not listed in the manifest, so check them
  // explicitly or a rename would only fail when a user clicks the toolbar icon.
  const openedByWorker = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
  for (const m of openedByWorker.matchAll(/getURL\("([^"]+)"\)/g)) {
    referenced.push(m[1]);
  }

  for (const rel of referenced) {
    const full = path.join(SRC, "..", rel);
    assert.ok(fs.existsSync(full), `manifest references a missing file: ${rel}`);
  }
});

test("the manifest does not declare a relaxed CSP for absent wasm", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(SRC, "..", "manifest.json"), "utf8"));
  const policy = JSON.stringify(manifest.content_security_policy || {});
  // The dictionary is a JSON index now; nothing is compiled to wasm, so the
  // extension should fall back to Chrome's stricter default policy.
  assert.ok(!policy.includes("wasm-unsafe-eval"), `unexpected CSP: ${policy}`);

  const sources = fs.readdirSync(SRC).filter((f) => f.endsWith(".js"));
  for (const file of sources) {
    const text = fs.readFileSync(path.join(SRC, file), "utf8");
    assert.ok(!/WebAssembly\s*\./.test(text), `${file} still uses WebAssembly`);
  }
});

test("the manifest declares the toolbar icons and they exist", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(SRC, "..", "manifest.json"), "utf8"));
  assert.ok(manifest.icons, "top-level icons are required for the extensions page");
  for (const size of ["16", "32", "48", "128"]) {
    assert.ok(manifest.icons[size], `missing ${size}px icon`);
  }
  // The toolbar renders its own set; without default_icon it falls back to a
  // generated letter tile.
  assert.ok(manifest.action.default_icon, "action.default_icon is required");
  for (const rel of [
    ...Object.values(manifest.icons),
    ...Object.values(manifest.action.default_icon),
  ]) {
    const full = path.join(SRC, "..", rel);
    assert.ok(fs.existsSync(full), `missing icon file: ${rel}`);
    const bytes = fs.readFileSync(full);
    assert.deepEqual(
      [...bytes.subarray(0, 8)],
      [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
      `${rel} is not a PNG`,
    );
    // A correctly named file with the wrong dimensions still renders wrong.
    const width = bytes.readUInt32BE(16);
    const height = bytes.readUInt32BE(20);
    const expected = Number(Object.entries(manifest.icons).find(([, v]) => v === rel)[0]);
    assert.equal(width, expected, `${rel} is ${width}px wide, expected ${expected}`);
    assert.equal(height, expected, `${rel} is ${height}px tall, expected ${expected}`);
  }
});
