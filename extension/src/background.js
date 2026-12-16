/**
 * Service worker: local vocabulary storage and the content-script message bus.
 *
 * MV3 workers are evicted when idle, so nothing is kept in module scope —
 * every handler re-opens IndexedDB. All networking (sync backends, dictionary)
 * must live here or in an offscreen document: content scripts are bound by the
 * host page's origin and cannot issue cross-origin requests even with
 * `host_permissions`.
 */

const DB_NAME = "reader-vocab";
const DB_VERSION = 1;

let dbPromise = null;

function openDb() {
  if (dbPromise) return dbPromise;
  dbPromise = new Promise((resolve, reject) => {
    const request = indexedDB.open(DB_NAME, DB_VERSION);
    request.onupgradeneeded = () => {
      const db = request.result;
      if (!db.objectStoreNames.contains("entries")) {
        const store = db.createObjectStore("entries", { keyPath: "entryId" });
        store.createIndex("lemma", "lemma", { unique: false });
        store.createIndex("bookId", "bookId", { unique: false });
        store.createIndex("identity", ["lemma", "bookId", "locator"], { unique: false });
      }
      if (!db.objectStoreNames.contains("words")) {
        db.createObjectStore("words", { keyPath: "lemma" });
      }
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
  return dbPromise;
}

function tx(db, stores, mode) {
  const transaction = db.transaction(stores, mode);
  return transaction;
}

function promisify(request) {
  return new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
}

/** Live (non-deleted) entries for a lemma. */
async function entriesForLemma(lemma) {
  const db = await openDb();
  const index = tx(db, "entries", "readonly").objectStore("entries").index("lemma");
  const rows = await promisify(index.getAll(lemma));
  return rows.filter((row) => !row.deletedAt);
}

/** Active entry count per lemma, i.e. the marker depth source. */
async function wordCounts() {
  const db = await openDb();
  const rows = await promisify(tx(db, "entries", "readonly").objectStore("entries").getAll());
  const words = await promisify(tx(db, "words", "readonly").objectStore("words").getAll());
  const mastered = new Set(words.filter((w) => w.masteredAt).map((w) => w.lemma));
  const counts = new Map();
  for (const row of rows) {
    if (row.deletedAt) continue;
    counts.set(row.lemma, (counts.get(row.lemma) || 0) + 1);
  }
  const out = [];
  for (const [lemma, count] of counts) {
    out.push({ lemma, count, mastered: mastered.has(lemma) });
  }
  return out;
}

async function findActiveEntry(lemma, bookId, locator) {
  const rows = await entriesForLemma(lemma);
  return rows.find((row) => row.bookId === bookId && row.locator === locator) || null;
}

async function addEntry(payload) {
  const db = await openDb();
  const existing = await findActiveEntry(payload.lemma, payload.bookId, payload.locator);
  if (existing) {
    return { status: "duplicate", entry: existing };
  }
  const now = Date.now();
  const entry = {
    entryId: crypto.randomUUID(),
    lemma: payload.lemma,
    wordForm: payload.wordForm,
    bookId: payload.bookId,
    sectionIndex: 0,
    locator: payload.locator,
    sentence: payload.sentence || payload.wordForm,
    createdAt: now,
    updatedAt: now,
    deletedAt: null,
  };
  const transaction = tx(db, ["entries", "words"], "readwrite");
  transaction.objectStore("entries").put(entry);
  const words = transaction.objectStore("words");
  const word = await promisify(words.get(entry.lemma));
  // Re-collecting a mastered word resumes study, matching the native core.
  words.put({
    lemma: entry.lemma,
    masteredAt: null,
    updatedAt: now,
    createdAt: word ? word.createdAt : now,
  });
  await new Promise((resolve, reject) => {
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error);
  });
  return { status: "inserted", entry };
}

async function removeEntry(entryId) {
  const db = await openDb();
  const store = tx(db, "entries", "readwrite").objectStore("entries");
  const entry = await promisify(store.get(entryId));
  if (!entry) return { removed: false };
  entry.deletedAt = Date.now();
  entry.updatedAt = entry.deletedAt;
  await promisify(store.put(entry));
  return { removed: true };
}

async function setMastered(lemma, mastered) {
  const db = await openDb();
  const now = Date.now();
  const store = tx(db, "words", "readwrite").objectStore("words");
  const word = (await promisify(store.get(lemma))) || { lemma, createdAt: now };
  word.masteredAt = mastered ? now : null;
  word.updatedAt = now;
  await promisify(store.put(word));
  return { lemma, mastered };
}

/** Payload for the card: sources plus mastery state. */
async function cardData(lemma) {
  const [entries, words] = await Promise.all([
    entriesForLemma(lemma),
    openDb().then((db) => promisify(tx(db, "words", "readonly").objectStore("words").get(lemma))),
  ]);
  return { lemma, entries, mastered: Boolean(words && words.masteredAt) };
}

const HANDLERS = {
  "vocab:card": (msg) => cardData(msg.lemma),
  "vocab:add": async (msg) => {
    const result = await addEntry(msg.payload);
    await broadcastCounts();
    return result;
  },
  "vocab:remove": async (msg) => {
    const result = await removeEntry(msg.entryId);
    await broadcastCounts();
    return result;
  },
  "vocab:mastered": async (msg) => {
    const result = await setMastered(msg.lemma, msg.mastered);
    await broadcastCounts();
    return result;
  },
  "vocab:counts": () => wordCounts(),
};

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  const handler = HANDLERS[message && message.type];
  if (!handler) return false;
  handler(message)
    .then((result) => sendResponse({ ok: true, result }))
    .catch((error) => sendResponse({ ok: false, error: String(error) }));
  return true; // keep the channel open for the async reply
});

// Let open tabs refresh their markers when the vocabulary changes.
async function broadcastCounts() {
  const counts = await wordCounts();
  const tabs = await chrome.tabs.query({});
  for (const tab of tabs) {
    if (!tab.id) continue;
    chrome.tabs
      .sendMessage(tab.id, { type: "vocab:countsChanged", counts })
      .catch(() => {
        /* the tab may not host our content script */
      });
  }
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({
    id: "reader-add-word",
    title: "Add to vocabulary book",
    contexts: ["selection"],
  });
});

chrome.contextMenus.onClicked.addListener((info, tab) => {
  if (info.menuItemId !== "reader-add-word" || !tab || !tab.id) return;
  chrome.tabs.sendMessage(tab.id, { type: "vocab:contextMenu" }).catch(() => {});
});

