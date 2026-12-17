// Guard behaviour in the marker pass.
//
// Reported failure: "Range.setStart: Offset 9188 is larger than the node's
// length (5)". The offsets are node-relative, so that combination means the
// node no longer held the text it was measured against -- the page mutated the
// DOM during the `await` that sits between walking and marking. `setStart` sat
// outside the try/catch, so it aborted the whole pass and no word got marked.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const SRC = path.join(import.meta.dirname, "..", "src");

/** A document whose createRange mimics Chrome's validation. */
function makeSandbox() {
  const nodes = [];
  const makeTextNode = (value, { connected = true } = {}) => {
    const node = {
      nodeType: 3,
      nodeValue: value,
      isConnected: connected,
      parentElement: { tagName: "P", closest: () => null },
    };
    nodes.push(node);
    return node;
  };

  const document = {
    body: {},
    createElement: () => ({
      style: {},
      dataset: {},
      setAttribute() {},
      append() {},
      classList: { add() {} },
    }),
    createElementNS: () => ({
      style: {},
      setAttribute() {},
      append() {},
    }),
    addEventListener() {},
    documentElement: { append() {} },
    querySelectorAll: () => [],
    createTreeWalker: () => ({ nextNode: () => null }),
    createRange() {
      let node = null;
      let start = 0;
      let end = 0;
      return {
        setStart(n, o) {
          if (!n || o > n.nodeValue.length || o < 0) {
            throw new DOMException(
              `Offset "${o}" is larger than the node's length (${n ? n.nodeValue.length : 0})`,
              "IndexSizeError",
            );
          }
          node = n;
          start = o;
        },
        setEnd(n, o) {
          if (!n || o > n.nodeValue.length || o < start) {
            throw new DOMException("bad end", "IndexSizeError");
          }
          end = o;
        },
        toString: () => (node ? node.nodeValue.slice(start, end) : ""),
        surroundContents() {
          throw new DOMException("not implemented in stub");
        },
      };
    },
  };

  const sandbox = {
    console: { ...console, warn() {}, error() {} },
    document,
    chrome: { runtime: { sendMessage: async () => ({ ok: true, result: [] }), onMessage: { addListener() {} } } },
    location: { href: "https://en.wikipedia.org/wiki/Vocabulary" },
    window: { getSelection: () => null, addEventListener() {}, scrollX: 0, scrollY: 0 },
    Node: { TEXT_NODE: 3 },
    NodeFilter: { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 },
    Element: class {},
    getComputedStyle: () => ({ fontSize: "16px" }),
    speechSynthesis: {},
    SpeechSynthesisUtterance: class {},
    navigator: {},
    DOMException: class DOMException extends Error {},
    setTimeout,
    clearTimeout,
    requestAnimationFrame: (fn) => fn(),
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
  };
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  for (const file of ["icons.js", "dict.js", "locator.js", "wordcard.js", "content.js"]) {
    // icons.js has an `export` for the module page; this context is not a module.
    const code = fs.readFileSync(path.join(SRC, file), "utf8")
      .replace(/^export\s*\{[^}]*\};?\s*$/gm, "");
    vm.runInContext(code, sandbox, { filename: file });
  }
  return { sandbox, makeTextNode };
}

const info = { lemma: "form", count: 1 };

test("an offset past the end of the node is refused, not thrown", () => {
  const { sandbox, makeTextNode } = makeSandbox();
  const node = makeTextNode("langu");
  const wrapWord = vm.runInContext("wrapWord", sandbox);
  // The exact shape of the reported crash.
  assert.equal(wrapWord(node, 9188, 9193, info, "langu"), false);
});

test("a node whose text changed under us is refused", () => {
  const { sandbox, makeTextNode } = makeSandbox();
  const node = makeTextNode("vocab");
  const wrapWord = vm.runInContext("wrapWord", sandbox);
  // Offsets are in range, but they no longer cover "form".
  assert.equal(wrapWord(node, 0, 4, info, "form"), false);
});

test("a detached node is refused", () => {
  const { sandbox, makeTextNode } = makeSandbox();
  const node = makeTextNode("", { connected: false });
  const wrapWord = vm.runInContext("wrapWord", sandbox);
  assert.equal(wrapWord(node, 0, 0, info, "form"), false);
});

test("a valid range is allowed through to wrapping", () => {
  const { sandbox, makeTextNode } = makeSandbox();
  const node = makeTextNode("a form here");
  const wrapWord = vm.runInContext("wrapWord", sandbox);
  // Reaches surroundContents, which the stub fails; false here means the
  // guards passed rather than rejecting the input.
  assert.equal(wrapWord(node, 2, 6, info, "form"), false);
  // And with the right text it must not be rejected by the text check.
  const exact = makeSandbox();
  const node2 = exact.makeTextNode("form");
  const wrap2 = vm.runInContext("wrapWord", exact.sandbox);
  let reachedSurround = false;
  exact.sandbox.document.createRange = () => {
    let n = null, s = 0, e = 0;
    return {
      setStart(x, o) { n = x; s = o; },
      setEnd(x, o) { e = o; },
      toString: () => n.nodeValue.slice(s, e),
      surroundContents() { reachedSurround = true; },
    };
  };
  wrap2(node2, 0, 4, info, "form");
  assert.equal(reachedSurround, true, "a valid range should reach surroundContents");
});
