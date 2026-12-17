// Words collected in the reader app, not in the browser.
//
// Those live in the book's own `state.json`, not in a `web:` site book. The
// browser only ever listed `web:` ids, so app-collected words never arrived --
// while browser-collected ones did, because the app does pull site books.
//
// A real book's state.json also holds its progress and notes; the merge must
// carry those through rather than replace the file with `{ vocabEntries }`.

import { test } from "node:test";
import assert from "node:assert/strict";

// The S3 client signs requests with WebCrypto and fetches; the storage layer
// asks chrome.storage for settings.
const settings = {
  enabled: true,
  endpoint: "https://s3.example.com",
  region: "auto",
  bucket: "reader",
  rootPath: "",
  accessKey: "AK",
  secretKey: "SK",
};
const bucket = new Map();
const etags = new Map();
const requests = [];
let seq = 0;
let failNextPut = false;
let omitEtags = false;
let blockConditionalHeaders = false;
let conditionalHttpStatus = 0;
let alwaysPreconditionFailed = false;

function setBucket(key, body) {
  bucket.set(key, body);
  seq += 1;
  etags.set(key, `"e${seq}"`);
}

function headersFor(etag) {
  return { get: (name) => (!omitEtags && name.toLowerCase() === "etag" ? etag : null) };
}

function requestHeader(init, name) {
  const headers = init.headers || {};
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() === name) return headers[key];
  }
  return null;
}

globalThis.chrome = {
  storage: {
    local: {
      get: async (key) => ({ [key]: settings }),
      set: async () => {},
    },
    onChanged: { addListener() {} },
  },
};

globalThis.fetch = async (url, init = {}) => {
  const u = new URL(url);
  // /reader/Reader/books/<id>/state.json  ->  Reader/books/<id>/state.json
  const key = decodeURIComponent(u.pathname).replace(/^\/reader\//, "");
  const method = init.method || "GET";
  if (method === "PUT") {
    const ifMatch = requestHeader(init, "if-match");
    const ifNoneMatch = requestHeader(init, "if-none-match");
    requests.push({ method, key, ifMatch, ifNoneMatch });
    if (blockConditionalHeaders && (ifMatch || ifNoneMatch)) {
      throw new TypeError("Failed to fetch");
    }
    if (conditionalHttpStatus && (ifMatch || ifNoneMatch)) {
      return { ok: false, status: conditionalHttpStatus, text: async () => "" };
    }
    if (alwaysPreconditionFailed && (ifMatch || ifNoneMatch)) {
      return { ok: false, status: 412, text: async () => "" };
    }
    if (failNextPut && key.includes("book-1")) {
      failNextPut = false;
      const current = bucket.get(key);
      if (current) {
        const state = JSON.parse(current);
        state.progress = { ...(state.progress || {}), fraction: 0.9 };
        setBucket(key, JSON.stringify(state));
      }
      return { ok: false, status: 412, text: async () => "" };
    }
    if (ifMatch && ifMatch !== etags.get(key)) {
      return { ok: false, status: 412, text: async () => "" };
    }
    if (ifNoneMatch === "*" && bucket.has(key)) {
      return { ok: false, status: 412, text: async () => "" };
    }
    setBucket(key, String(init.body));
    return { ok: true, status: 200, headers: headersFor(etags.get(key)), text: async () => "" };
  }
  const q = u.searchParams;
  if (q.get("list-type")) {
    const prefix = q.get("prefix") || "";
    const keys = [...bucket.keys()].filter((k) => k.startsWith(prefix));
    return {
      ok: true,
      status: 200,
      text: async () => keys.map((k) => `<Key>${k}</Key>`).join(""),
    };
  }
  requests.push({
    method,
    key,
    ifMatch: requestHeader(init, "if-match"),
    ifNoneMatch: requestHeader(init, "if-none-match"),
  });
  const body = bucket.get(key);
  return body === undefined
    ? { ok: false, status: 404, text: async () => "" }
    : { ok: true, status: 200, headers: headersFor(etags.get(key)), text: async () => body };
};

const { syncAll } = await import("../src/syncstore.js");

const bookEntry = (id, lemma, updatedAt, extra = {}) => ({
  entryId: id,
  lemma,
  wordForm: lemma,
  bookId: "book-1",
  sectionIndex: 0,
  locator: "range:120:125",
  sentence: `${lemma} in a book.`,
  createdAt: updatedAt,
  updatedAt,
  deletedAt: null,
  ...extra,
});

function freshBucket() {
  bucket.clear();
  etags.clear();
  requests.length = 0;
  seq = 0;
  failNextPut = false;
  omitEtags = false;
  blockConditionalHeaders = false;
  conditionalHttpStatus = 0;
  alwaysPreconditionFailed = false;
  setBucket(
    "Reader/books/book-1/state.json",
    JSON.stringify({
      progress: { bookId: "book-1", sectionIndex: 3, locator: "range:0:0", fraction: 0.4 },
      notes: [{ noteId: "n1", bookId: "book-1" }],
      vocabEntries: [bookEntry("app-1", "exchange", 100)],
    }),
  );
  setBucket(
    "Reader/index.json",
    JSON.stringify({
      books: [{ bookId: "book-1", title: "The Great Book", format: "EPUB" }],
    }),
  );
  setBucket("Reader/vocab_status.json", JSON.stringify({ words: [] }));
}

function memoryStore(initialEntries = []) {
  const seen = { applied: [], titles: [], statuses: [] };
  return {
    seen,
    async bookIds() {
      return [...new Set(initialEntries.map((e) => e.bookId))];
    },
    async entriesForBook(bookId) {
      return initialEntries.filter((e) => e.bookId === bookId);
    },
    async applyRemoteEntries(entries) {
      seen.applied.push(entries);
    },
    async allWordStatuses() {
      return [];
    },
    async applyRemoteWordStatuses(statuses) {
      seen.statuses.push(statuses);
    },
    async applyBookTitles(rows) {
      seen.titles.push(...rows);
    },
  };
}

test("sync pulls vocabulary from real books, not only site books", async () => {
  freshBucket();
  const store = memoryStore();
  await syncAll(store, settings);

  const pulled = store.seen.applied.flat();
  assert.ok(
    pulled.some((e) => e.entryId === "app-1" && e.lemma === "exchange"),
    "the app's word should be pulled into the browser",
  );
});

test("book titles from the index are stored for citing those sources", async () => {
  freshBucket();
  const store = memoryStore();
  await syncAll(store, settings);

  const title = store.seen.titles.find((t) => t.bookId === "book-1");
  assert.ok(title, "the book title is recorded");
  assert.equal(title.title, "The Great Book");
});

test("writing back preserves the rest of a book's state.json", async () => {
  freshBucket();
  // A browser-side entry for the same book, newer than what the bucket holds,
  // forces a push.
  const store = memoryStore([bookEntry("browser-1", "directly", 200, { locator: "range:900:908" })]);
  // Make the merge see an additional entry that only exists locally.
  store.bookIds = async () => ["book-1"];
  store.entriesForBook = async (bookId) => [
    bookEntry("browser-1", "directly", 200, { locator: "range:900:908" }),
  ];
  await syncAll(store, settings);

  const written = JSON.parse(bucket.get("Reader/books/book-1/state.json"));
  assert.ok(Array.isArray(written.vocabEntries), "vocabulary is written");
  assert.equal(written.vocabEntries.length, 2, "both sides kept");
  assert.deepEqual(written.progress, {
    bookId: "book-1",
    sectionIndex: 3,
    locator: "range:0:0",
    fraction: 0.4,
  });
  assert.deepEqual(written.notes, [{ noteId: "n1", bookId: "book-1" }]);
});

test("the state payload is untouched when nothing needs pushing", async () => {
  freshBucket();
  const before = bucket.get("Reader/books/book-1/state.json");
  const store = memoryStore();
  await syncAll(store, settings);
  assert.equal(bucket.get("Reader/books/book-1/state.json"), before);
});

test("writes are conditional on ETag and retry after a precondition failure", async () => {
  freshBucket();
  failNextPut = true;
  const store = memoryStore();
  store.bookIds = async () => ["book-1", "book-2"];
  store.entriesForBook = async (bookId) =>
    bookId === "book-1"
      ? [bookEntry("browser-1", "directly", 200, { locator: "range:900:908" })]
      : [bookEntry("new-1", "problem", 300, { bookId: "book-2", locator: "range:1:8" })];

  await syncAll(store, settings);

  const book1Puts = requests.filter(
    (r) => r.method === "PUT" && r.key === "Reader/books/book-1/state.json",
  );
  assert.equal(book1Puts.length, 2, "first write fails with 412, retry succeeds");
  assert.match(book1Puts[0].ifMatch, /^"e/);
  assert.match(book1Puts[1].ifMatch, /^"e/);
  assert.notEqual(book1Puts[1].ifMatch, book1Puts[0].ifMatch);

  const merged = JSON.parse(bucket.get("Reader/books/book-1/state.json"));
  assert.equal(merged.progress.fraction, 0.9, "the concurrent update is preserved");
  assert.equal(merged.vocabEntries.length, 2);

  const book2Puts = requests.filter(
    (r) => r.method === "PUT" && r.key === "Reader/books/book-2/state.json",
  );
  assert.equal(book2Puts.length, 1);
  assert.equal(book2Puts[0].ifNoneMatch, "*", "new files are created conditionally");
});

test("a locally deleted source is uploaded as a tombstone", async () => {
  freshBucket();
  const store = memoryStore([
    bookEntry("app-1", "exchange", 200, { deletedAt: 200, updatedAt: 200 }),
  ]);
  await syncAll(store, settings);
  const written = JSON.parse(bucket.get("Reader/books/book-1/state.json"));
  const entry = written.vocabEntries.find((e) => e.entryId === "app-1");
  assert.ok(entry, "the entry still exists as a tombstone");
  assert.equal(entry.deletedAt, 200);
});

test("a legacy config without exposed ETags still uploads deletions", async () => {
  freshBucket();
  omitEtags = true;
  const store = memoryStore([
    bookEntry("app-1", "exchange", 200, { deletedAt: 200, updatedAt: 200 }),
  ]);
  const result = await syncAll(store, settings);
  assert.deepEqual(result.failures, []);
  const written = JSON.parse(bucket.get("Reader/books/book-1/state.json"));
  const entry = written.vocabEntries.find((e) => e.entryId === "app-1");
  assert.equal(entry.deletedAt, 200);
  const put = requests.find((r) => r.method === "PUT" && r.key.includes("book-1"));
  assert.equal(put.ifMatch, null, "falls back to an unconditional write");
});

test("a bucket CORS policy blocking conditional headers still uploads", async () => {
  freshBucket();
  blockConditionalHeaders = true;
  const store = memoryStore([
    bookEntry("app-1", "exchange", 200, { deletedAt: 200, updatedAt: 200 }),
  ]);
  const result = await syncAll(store, settings);
  assert.deepEqual(result.failures, []);
  const written = JSON.parse(bucket.get("Reader/books/book-1/state.json"));
  assert.equal(written.vocabEntries.find((e) => e.entryId === "app-1").deletedAt, 200);
  const puts = requests.filter((r) => r.method === "PUT" && r.key.includes("book-1"));
  assert.equal(puts.length, 2, "conditional attempt followed by unconditional fallback");
  assert.equal(puts[1].ifMatch, null);
});

test("a server rejecting conditional headers with 4xx/5xx still syncs", async () => {
  freshBucket();
  conditionalHttpStatus = 501;
  const store = memoryStore([
    bookEntry("app-1", "exchange", 200, { deletedAt: 200, updatedAt: 200 }),
  ]);
  const result = await syncAll(store, settings);
  assert.deepEqual(result.failures, []);
  const written = JSON.parse(bucket.get("Reader/books/book-1/state.json"));
  assert.equal(written.vocabEntries.find((e) => e.entryId === "app-1").deletedAt, 200);
});

test("a server that always returns 412 eventually writes unconditionally", async () => {
  freshBucket();
  alwaysPreconditionFailed = true;
  const store = memoryStore([
    bookEntry("app-1", "exchange", 200, { deletedAt: 200, updatedAt: 200 }),
  ]);
  const result = await syncAll(store, settings);
  assert.deepEqual(result.failures, []);
  const written = JSON.parse(bucket.get("Reader/books/book-1/state.json"));
  assert.equal(written.vocabEntries.find((e) => e.entryId === "app-1").deletedAt, 200);
  const puts = requests.filter((r) => r.method === "PUT" && r.key.includes("book-1"));
  assert.ok(puts.length >= 2);
  assert.equal(puts[puts.length - 1].ifMatch, null);
});
