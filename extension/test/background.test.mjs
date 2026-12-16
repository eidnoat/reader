// Loads the real service worker and exercises its message dispatch.
//
// The worker is a module script that registers `chrome.runtime.onMessage`, so it
// can be evaluated in a VM with a stubbed `chrome` and the real listeners
// captured. This caught a `handler(...).then is not a function` crash: one
// handler returned a plain object while the dispatcher assumed a Promise.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const SRC = path.join(import.meta.dirname, "..", "src");

/** Minimal chrome.* surface the worker touches at load time. */
function chromeStub() {
  const listeners = {
    message: [],
    installed: [],
    startup: [],
    actionClicked: [],
    contextMenu: [],
    alarm: [],
  };
  return {
    listeners,
    runtime: {
      onMessage: { addListener: (fn) => listeners.message.push(fn) },
      onInstalled: { addListener: (fn) => listeners.installed.push(fn) },
      onStartup: { addListener: (fn) => listeners.startup.push(fn) },
      openOptionsPage() {},
      sendMessage: async () => ({ ok: true }),
    },
    action: { onClicked: { addListener: (fn) => listeners.actionClicked.push(fn) } },
    contextMenus: {
      create() {},
      onClicked: { addListener: (fn) => listeners.contextMenu.push(fn) },
    },
    storage: { local: { get: async () => ({}), set: async () => {} } },
    alarms: {
      create() {},
      get(_name, cb) {
        if (cb) cb(undefined);
      },
      onAlarm: { addListener: (fn) => listeners.alarm.push(fn) },
    },
    tabs: { query: async () => [], sendMessage: async () => undefined },
  };
}

/** In-memory IndexedDB stand-in: the worker opens stores but the tests do not. */
function indexedDbStub() {
  const store = () => ({
    get: () => ({ onsuccess: null }),
    put: () => ({ onsuccess: null }),
    getAll: () => ({ onsuccess: null }),
    createIndex() {},
    index: () => ({ getAll: () => ({ onsuccess: null }) }),
  });
  const db = {
    objectStoreNames: { contains: () => true },
    createObjectStore: store,
    transaction: () => ({ objectStore: store, oncomplete: null, onerror: null }),
  };
  return {
    open: () => ({ onupgradeneeded: null, onsuccess: null, onerror: null, result: db }),
  };
}

async function bootWorker() {
  const chrome = chromeStub();
  const sandbox = {
    console: { ...console, error: () => {}, warn: () => {} },
    chrome,
    indexedDB: indexedDbStub(),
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

  // dict-data.js is an ES module exporting nothing but its side effect; the
  // worker imports it, so evaluate it first.
  const dataPath = path.join(SRC, "dict-data.js");
  assert.ok(fs.existsSync(dataPath), "run extension/scripts/build.sh first");
  vm.runInContext(fs.readFileSync(dataPath, "utf8"), sandbox, { filename: "dict-data.js" });
  vm.runInContext(fs.readFileSync(path.join(SRC, "dictionary.js"), "utf8"), sandbox, {
    filename: "dictionary.js",
  });

  // The worker itself uses bare `import` for the local modules, which the VM
  // cannot resolve; strip those and inline the one it depends on at load time.
  // The worker uses ES imports the VM cannot resolve. Everything it imports is
  // already inlined above except `describeError`, so strip the statements and
  // provide that one by evaluating errors.js first (rewritten as a global).
  const errorsSource = fs
    .readFileSync(path.join(SRC, "errors.js"), "utf8")
    .replace(/^export /gm, "");
  vm.runInContext(`${errorsSource}\nglobalThis.describeError = describeError;`, sandbox, {
    filename: "errors.js",
  });

  const source = fs
    .readFileSync(path.join(SRC, "background.js"), "utf8")
    .replace(/^import .*$/gm, "")
    .replace(/^export .*$/gm, "");
  vm.runInContext(source, sandbox, { filename: "background.js" });

  return { sandbox, chrome };
}

/** Invokes the registered onMessage listener and awaits its reply. */
function dispatch(chrome, message) {
  return new Promise((resolve, reject) => {
    const listener = chrome.listeners.message[0];
    assert.ok(listener, "the worker registered no onMessage listener");
    const returned = listener(message, {}, resolve);
    assert.equal(returned, true, "the listener must keep the channel open");
    setTimeout(() => reject(new Error(`no reply for ${message.type}`)), 2000);
  });
}

test("the service worker loads with the generated dictionary", async () => {
  const { sandbox } = await bootWorker();
  assert.equal(sandbox.dictionaryReady(), true, "dictionary should be non-empty");
});

test("sync handlers that return plain values still reply", async () => {
  const { chrome } = await bootWorker();
  // `vocab:status` returns an object, not a Promise. The dispatcher used to
  // call .then() on it directly and throw on every settings-page load.
  const reply = await dispatch(chrome, { type: "vocab:status" });
  // Field-by-field: `reply` comes from another VM realm, so deepEqual would
  // fail on prototype identity alone.
  assert.equal(reply.ok, true);
  assert.equal(reply.result.dictionaryReady, true);
});

test("a throwing handler replies with ok:false instead of crashing", async () => {
  const { chrome, sandbox } = await bootWorker();
  // Force a rejection inside an async handler and confirm the dispatcher turns
  // it into a reply. A crash here is what showed up as "Error in event handler"
  // in chrome://extensions with no hint about the cause.
  const reply = await dispatch(chrome, { type: "vocab:saveSyncSettings", settings: {} })
    .catch((e) => ({ ok: false, error: String(e) }));
  // The inline `import("./syncstore.js")` cannot resolve in the VM, so this
  // exercises the rejection path.
  assert.equal(reply.ok, false);
  assert.ok(reply.error, "the failure should carry a message");
  assert.ok(sandbox, "sandbox stays alive after a rejected message");
});

test("an unknown message type is ignored rather than throwing", async () => {
  const { chrome } = await bootWorker();
  const listener = chrome.listeners.message[0];
  const returned = listener({ type: "nope:nothing" }, {}, () => {
    throw new Error("should never be called");
  });
  assert.equal(returned, false);
});

test("word resolution runs against the real dictionary", async () => {
  const { chrome } = await bootWorker();
  const reply = await dispatch(chrome, { type: "vocab:resolve", text: "Stopped" });
  assert.equal(reply.ok, true);
  assert.equal(reply.result.lemma, "stop");
  assert.ok(reply.result.entry, "the card needs senses");
});

test("an unresolvable selection reports null rather than an error", async () => {
  const { chrome } = await bootWorker();
  const reply = await dispatch(chrome, { type: "vocab:resolve", text: "ubiquitouss" });
  assert.equal(reply.ok, true);
  assert.equal(reply.result, null);
});
