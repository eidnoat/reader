// Structural guards for content.js.
//
// A string-replace patch once inserted the debug helper into the middle of
// `openCard`, splitting its card callbacks four times. The file still parsed --
// nested function declarations are legal -- so no syntax or load check caught
// it; the symptom was simply that collecting a word stopped refreshing the
// markers. These assertions look at shape, not behaviour.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const SRC = path.join(import.meta.dirname, "..", "src");
const source = fs.readFileSync(path.join(SRC, "content.js"), "utf8");

/** Text of a top-level function, from its declaration to the matching brace. */
function functionBody(name) {
  const start = source.indexOf(`function ${name}(`);
  if (start < 0) return null;
  let depth = 0;
  let seen = false;
  for (let i = source.indexOf("{", start); i < source.length; i += 1) {
    if (source[i] === "{") {
      depth += 1;
      seen = true;
    } else if (source[i] === "}") {
      depth -= 1;
      if (seen && depth === 0) return source.slice(start, i + 1);
    }
  }
  return null;
}

test("openCard declares each card callback exactly once", () => {
  const body = functionBody("openCard");
  assert.ok(body, "openCard must exist");
  for (const key of [
    "onCollect:",
    "onRemove:",
    "onRemoveAll:",
    "onToggleMastered:",
    "onOpenWordbook:",
    "onDismiss:",
  ]) {
    const count = body.split(key).length - 1;
    assert.equal(count, 1, `${key} appears ${count} times inside openCard`);
  }
});

test("collecting a word refreshes the markers", () => {
  const body = functionBody("openCard");
  assert.match(body, /onCollect:[\s\S]{0,600}refreshMarkers\(\)/);
});

test("the debug helper is declared once, after openCard", () => {
  const occurrences = source.split("ReaderVocabDebug").length - 1;
  assert.ok(occurrences >= 1 && occurrences <= 2, `ReaderVocabDebug appears ${occurrences} times`);
  const openCardAt = source.indexOf("async function openCard(");
  const debugAt = source.indexOf("globalThis.ReaderVocabDebug");
  assert.ok(debugAt > openCardAt, "the debug helper must not be nested inside openCard");
});

test("no other global is assigned inside openCard", () => {
  // The failure mode was a top-level block landing mid-function.
  const body = functionBody("openCard");
  assert.doesNotMatch(body, /^globalThis\./m);
});

test("wrapWord guards before touching a Range", () => {
  const body = functionBody("wrapWord");
  const guardAt = body.indexOf("end > text.length");
  const rangeAt = body.indexOf("createRange()");
  assert.ok(guardAt > 0, "the bounds guard must exist");
  assert.ok(guardAt < rangeAt, "the guard must run before createRange");
});

test("selecting a word opens the card directly", () => {
  // The intermediate "Word" button was removed: a valid selection already says
  // what the reader wants, and the native apps open the card on selection.
  assert.doesNotMatch(source, /showMenu\(/, "no intermediate menu should remain");
  assert.doesNotMatch(source, /data-reader-vocab-menu/, "no menu element should remain");
  const mouseup = source.slice(source.indexOf('addEventListener("mouseup"'));
  const handler = mouseup.slice(0, mouseup.indexOf("});") + 3);
  assert.match(handler, /openCard\(info\)/, "the mouseup handler must open the card");
});

test("an invalid selection still does nothing", () => {
  // Only a collectible word reaches openCard; the guard lives in
  // currentSelectionInfo, which returns null for everything else.
  const body = functionBody("currentSelectionInfo");
  assert.match(body, /return null/);
  assert.match(source, /if \(info\) openCard\(info\)/, "no card without a resolved word");
});

test("the service worker uses no dynamic import", () => {
  // Saving sync settings threw "import() is disallowed on ServiceWorkerGlobalScope"
  // because the handler loaded syncstore lazily. Everything must be a static
  // import at the top of the module.
  const worker = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
  const withoutComments = worker
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/^\s*\/\/.*$/gm, "");
  assert.doesNotMatch(
    withoutComments,
    /(?:^|[^\w.])import\s*\(/m,
    "dynamic import() is not allowed in a service worker",
  );
});

test("every named import used by the worker is a static top-level import", () => {
  const worker = fs.readFileSync(path.join(SRC, "background.js"), "utf8");
  // saveSettings is used in a handler, so it has to arrive via the top import.
  assert.match(worker, /^import \{[^}]*saveSettings[^}]*\} from "\.\/syncstore\.js";/m);
});
