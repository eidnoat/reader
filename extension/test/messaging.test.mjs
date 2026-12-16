// Message plumbing between the content script and the worker.
//
// These cover the failure that made selections do nothing: an MV3 worker is
// evicted after ~30s idle, and the first message after a pause rejects with
// "Receiving end does not exist". The old code caught that and returned null,
// so the menu silently never appeared and nothing pointed at the cause.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const SRC = path.join(import.meta.dirname, "..", "src");

function loadDict(sendMessage) {
  const sandbox = {
    console,
    chrome: { runtime: { sendMessage } },
    setTimeout,
    clearTimeout,
    RegExp,
    Error,
    String,
    Promise,
  };
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(path.join(SRC, "dict.js"), "utf8"), sandbox, {
    filename: "dict.js",
  });
  return sandbox.ReaderVocabDict;
}

const OK = { ok: true, result: { lemma: "run", wordForm: "run", entry: null } };

test("a sleeping worker is retried instead of reported as not-a-word", async () => {
  let calls = 0;
  const dict = loadDict(async () => {
    calls += 1;
    if (calls === 1) throw new Error("Could not establish connection. Receiving end does not exist.");
    return OK;
  });
  const resolved = await dict.resolveWord("run");
  assert.equal(calls, 2, "should have retried once");
  assert.equal(resolved.lemma, "run");
});

test("a genuinely unresolvable word returns null without retrying", async () => {
  let calls = 0;
  const dict = loadDict(async () => {
    calls += 1;
    return { ok: true, result: null };
  });
  assert.equal(await dict.resolveWord("ubiquitouss"), null);
  assert.equal(calls, 1, "a real answer must not be retried");
});

test("the worker is not retried forever", async () => {
  let calls = 0;
  const dict = loadDict(async () => {
    calls += 1;
    throw new Error("Receiving end does not exist.");
  });
  await assert.rejects(() => dict.resolveWord("run"));
  assert.equal(calls, 2, "exactly one retry");
});

test("an unreachable worker throws so the caller can report it", async () => {
  const dict = loadDict(async () => {
    throw new Error("Receiving end does not exist.");
  });
  // The distinction matters: null means "not a word", a throw means "could not
  // ask", and only the latter should wake the user up.
  await assert.rejects(() => dict.resolveWord("run"), /Receiving end/);
});

test("a non-transient error is not retried", async () => {
  let calls = 0;
  const dict = loadDict(async () => {
    calls += 1;
    throw new Error("Extension context invalidated.");
  });
  await assert.rejects(() => dict.resolveWord("run"));
  assert.equal(calls, 1, "only the sleeping-worker case is retried");
});

test("the structural guard rejects junk before any message is sent", async () => {
  let calls = 0;
  const dict = loadDict(async () => {
    calls += 1;
    return OK;
  });
  assert.equal(await dict.resolveWord("123"), null);
  assert.equal(await dict.resolveWord("two words"), null);
  assert.equal(calls, 0, "no round trip for text that cannot be a word");
});
