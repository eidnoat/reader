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
    bucket.set(key, String(init.body));
    return { ok: true, status: 200, text: async () => "" };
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
  const body = bucket.get(key);
  return body === undefined
    ? { ok: false, status: 404, text: async () => "" }
    : { ok: true, status: 200, text: async () => body };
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
  bucket.set(
    "Reader/books/book-1/state.json",
    JSON.stringify({
      progress: { bookId: "book-1", sectionIndex: 3, locator: "range:0:0", fraction: 0.4 },
      notes: [{ noteId: "n1", bookId: "book-1" }],
      vocabEntries: [bookEntry("app-1", "exchange", 100)],
    }),
  );
  bucket.set(
    "Reader/index.json",
    JSON.stringify({
      books: [{ bookId: "book-1", title: "The Great Book", format: "EPUB" }],
    }),
  );
  bucket.set("Reader/vocab_status.json", JSON.stringify({ words: [] }));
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
