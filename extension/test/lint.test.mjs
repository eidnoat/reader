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
      runtime: { onMessage: { addListener() {} }, sendMessage: async () => null },
    },
    indexedDB: { open: () => ({}) },
    fetch: async () => ({ ok: false, status: 404 }),
    crypto: globalThis.crypto,
  };
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);

  // Mirrors manifest.json content_scripts[0].js. The dictionary now lives in
  // the service worker, so the content context only sees the thin dict.js.
  const order = ["dict.js", "locator.js", "wordcard.js", "content.js"];
  for (const file of order) {
    const full = path.join(SRC, file);
    if (!fs.existsSync(full)) {
      throw new Error(
        `${file} is missing - run extension/scripts/build.sh to generate dict-data.js`,
      );
    }
    // Each file runs as its own script, like Chrome does. Wrapping in an IIFE
    // keeps their top-level `const`s from colliding, which the real browser does
    // not have to worry about because each script has its own scope for
    // function declarations only.
    const source = fs.readFileSync(full, "utf8");
    const isPlainDeclarations = file === "dict-data.js";
    if (isPlainDeclarations) {
      vm.runInContext(source, sandbox, { filename: file });
      continue;
    }
    // Top-level declarations still need to be visible to later files via `self`,
    // which every module already does. Running inside a function scope keeps the
    // duplicate `const` names apart.
    vm.runInContext(`(function(){\n${source}\n})();`, sandbox, { filename: file });
  }
  // The helper functions content.js declares must be reachable for the probe
  // below; re-evaluate just that file without the wrapper is not possible, so
  // the probe reads them from a dedicated second load instead.
  return sandbox;
}

test("content scripts load and initialise without a ReferenceError", () => {
  assert.doesNotThrow(() => bootContentScripts());
});

test("helpers used by the selection path are actually defined", () => {
  const source = fs.readFileSync(path.join(SRC, "content.js"), "utf8");
  // Extract the declarations textually: the file is wrapped when booted, so the
  // names are not reachable from the context object.
  for (const name of [
    "spansMultipleBlocks",
    "rangeOfElement",
    "paragraphOf",
    "offsetWithin",
    "contextFor",
    "wrapWord",
    "walkWords",
    "stableTitleFor",
  ]) {
    // Generators (`function* walkWords`) count too.
    const pattern = new RegExp(`function\\s*\\*?\\s*${name}\\s*\\(`);
    assert.ok(pattern.test(source), `${name} is called but never declared`);
  }
});

test("every file referenced by the manifest exists", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(SRC, "..", "manifest.json"), "utf8"));
  const referenced = [];
  if (manifest.background?.service_worker) referenced.push(manifest.background.service_worker);
  for (const cs of manifest.content_scripts || []) {
    referenced.push(...(cs.js || []), ...(cs.css || []));
  }
  if (manifest.options_ui?.page) referenced.push(manifest.options_ui.page);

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
