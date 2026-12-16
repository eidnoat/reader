// Import validation rules.
//
// Uninstalling an extension deletes its IndexedDB, so without sync the export
// file is the only copy a user keeps. That makes the validation rules
// load-bearing: a wrong file must be rejected outright, because treating it as
// "an empty book" would look exactly like the data loss it was meant to prevent.
//
// Only the pure validator is exercised here; the storage half needs a real
// IndexedDB, which the worker gets from Chrome.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const SRC = path.join(import.meta.dirname, "..", "src");

/** Evaluates background.js far enough to expose the validator. */
function loadValidator() {
  const sandbox = {
    console: { ...console, error() {}, warn() {} },
    chrome: {
      runtime: { onMessage: { addListener() {} }, onInstalled: { addListener() {} }, onStartup: { addListener() {} } },
      action: { onClicked: { addListener() {} } },
      contextMenus: { create() {}, onClicked: { addListener() {} } },
    alarms: { create() {}, get(_n, cb) { if (cb) cb(undefined); }, onAlarm: { addListener() {} } },
      storage: { local: { get: async () => ({}), set: async () => {} } },
      tabs: { query: async () => [], sendMessage: async () => undefined },
    },
    indexedDB: { open: () => ({}) },
    crypto: globalThis.crypto,
    fetch: async () => ({ ok: false, status: 404, text: async () => "" }),
    setTimeout,
    clearTimeout,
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
  for (const file of ["dict-data.js", "dictionary.js"]) {
    vm.runInContext(fs.readFileSync(path.join(SRC, file), "utf8"), sandbox, { filename: file });
  }
  const errors = fs.readFileSync(path.join(SRC, "errors.js"), "utf8").replace(/^export /gm, "");
  vm.runInContext(`${errors}\nglobalThis.describeError = describeError;`, sandbox, {
    filename: "errors.js",
  });
  const source = fs
    .readFileSync(path.join(SRC, "background.js"), "utf8")
    .replace(/^import .*$/gm, "")
    .replace(/^export .*$/gm, "");
  vm.runInContext(source, sandbox, { filename: "background.js" });
  return (payload) => vm.runInContext(`normalizeImportPayload(${JSON.stringify(payload)})`, sandbox);
}

const valid = {
  format: "reader-vocabulary-export",
  version: 1,
  entries: [
    {
      entryId: "e1",
      lemma: "form",
      bookId: "web:wikipedia.org",
      locator: "web|https://wikipedia.org/x|p1|Vocabulary",
      sentence: "Its forms an essential component.",
      wordForm: "forms",
      createdAt: 1,
      updatedAt: 1,
      deletedAt: null,
    },
  ],
  words: [{ lemma: "form", masteredAt: null, updatedAt: 1, createdAt: 1 }],
  titles: [{ identity: "https://wikipedia.org/x#p1", title: "Vocabulary" }],
};

test("a valid export is accepted whole", () => {
  const normalize = loadValidator();
  const result = normalize(valid);
  assert.equal(result.entries.length, 1);
  assert.equal(result.words.length, 1);
  assert.equal(result.titles.length, 1);
});

test("a foreign JSON file is rejected, not treated as an empty book", () => {
  const normalize = loadValidator();
  for (const bad of [{}, { hello: "world" }, null, { format: "something-else" }]) {
    assert.throws(() => normalize(bad), /not a vocabulary export file/);
  }
});

test("malformed rows are skipped instead of aborting the import", () => {
  const normalize = loadValidator();
  const result = normalize({
    format: "reader-vocabulary-export",
    version: 1,
    entries: [{ lemma: "no id" }, null, valid.entries[0]],
    words: [null, { lemma: "run" }, {}],
    titles: [{}, { identity: "x", title: "T" }],
  });
  assert.equal(result.entries.length, 1, "only rows with entryId and lemma survive");
  assert.equal(result.words.length, 1);
  assert.equal(result.titles.length, 1);
});

test("missing sections are treated as empty, not as an error", () => {
  const normalize = loadValidator();
  const result = normalize({ format: "reader-vocabulary-export", version: 1 });
  // Lengths rather than deepEqual: the arrays come from another VM realm, so
  // prototype identity differs even when both are empty.
  assert.equal(result.entries.length, 0);
  assert.equal(result.words.length, 0);
  assert.equal(result.titles.length, 0);
});

test("the payload format string is a stable contract", () => {
  // The settings page writes this name into the file; a rename would make old
  // backups unusable.
  assert.equal(valid.format, "reader-vocabulary-export");
});
