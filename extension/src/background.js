/**
 * Service worker: local vocabulary storage and the content-script message bus.
 *
 * MV3 workers are evicted when idle, so nothing is kept in module scope —
 * every handler re-opens IndexedDB. All networking (sync backends, dictionary)
 * must live here or in an offscreen document: content scripts are bound by the
 * host page's origin and cannot issue cross-origin requests even with
 * `host_permissions`.
 */

import {
  syncAll,
  loadSettings,
  saveSettings,
  clearSettings,
  isSettingsComplete,
  verifySettings,
  describeActiveTarget,
} from "./syncstore.js";

/**
 * The dictionary modules are classic scripts that publish onto `self`, which in
 * a module service worker *is* the global scope. Importing them for their side
 * effects keeps a single copy resident here instead of one per tab: injecting
 * the 5.5 MB index into `content_scripts` cost every page its own parse.
 */
import "./dict-data.js";
import "./dictionary.js";
import { describeError } from "./errors.js";

const DB_NAME = "reader-vocab";
const DB_VERSION = 3;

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
      if (!db.objectStoreNames.contains("titles")) {
        // Remembers the title first captured for a source location. The title
        // is part of the stored locator, which participates in the core's
        // uniqueness constraint, so a page rename must not mint a second source.
        db.createObjectStore("titles", { keyPath: "identity" });
      }
      if (!db.objectStoreNames.contains("bookTitles")) {
        // Book titles from the remote `index.json`, so a word collected in the
        // app can name its book instead of showing a bare id hash.
        db.createObjectStore("bookTitles", { keyPath: "bookId" });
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
    out.push({
      lemma,
      count,
      mastered: mastered.has(lemma),
      // Every surface form, straight from the dictionary's reverse index, so
      // irregulars (`ran`, `went`, `children`) are highlighted too. The old
      // rule-based expansion only knew regular suffixes.
      forms: globalThis.ReaderVocabDictionary.formsForLemma(lemma),
    });
  }
  return out;
}

/**
 * Aggregated view for the vocabulary page.
 *
 * One row per lemma with its live source count, mastery state, the timestamp of
 * the newest source, and the sources themselves (the detail pane renders them).
 */
async function wordbookList() {
  const db = await openDb();
  const rows = await promisify(tx(db, "entries", "readonly").objectStore("entries").getAll());
  const words = await promisify(tx(db, "words", "readonly").objectStore("words").getAll());
  const mastery = new Map(words.map((w) => [w.lemma, w]));

  const byLemma = new Map();
  for (const row of rows) {
    if (row.deletedAt) continue;
    let record = byLemma.get(row.lemma);
    if (!record) {
      record = { lemma: row.lemma, sources: [], lastCreatedAt: 0 };
      byLemma.set(row.lemma, record);
    }
    record.sources.push({
      entryId: row.entryId,
      wordForm: row.wordForm,
      bookId: row.bookId,
      locator: row.locator,
      sentence: row.sentence,
      createdAt: row.createdAt,
      bookTitle: "",
    });
    if ((row.createdAt || 0) > record.lastCreatedAt) record.lastCreatedAt = row.createdAt || 0;
  }

  const titles = await bookTitleMap(
    [...byLemma.values()].flatMap((record) => record.sources.map((s) => s.bookId)),
  );
  for (const record of byLemma.values()) {
    for (const source of record.sources) {
      source.bookTitle = titles.get(source.bookId) || "";
    }
  }

  const out = [];
  for (const record of byLemma.values()) {
    record.sources.sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0));
    const word = mastery.get(record.lemma);
    out.push({
      lemma: record.lemma,
      count: record.sources.length,
      mastered: Boolean(word && word.masteredAt),
      masteredAt: (word && word.masteredAt) || null,
      lastCreatedAt: record.lastCreatedAt,
      sources: record.sources,
      entry: globalThis.ReaderVocabDictionary.lookup(record.lemma),
    });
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
  const titles = await bookTitleMap(entries.map((e) => e.bookId));
  return {
    lemma,
    entries: entries.map((entry) => ({
      ...entry,
      bookTitle: titles.get(entry.bookId) || "",
    })),
    mastered: Boolean(words && words.masteredAt),
  };
}

/**
 * Titles of the given books, from the remote index fetched during sync.
 *
 * Empty for site books: their name is the host, which the caller derives from
 * the id.
 */
async function bookTitleMap(bookIds) {
  const ids = [...new Set(bookIds || [])];
  if (!ids.length) return new Map();
  const db = await openDb();
  const store = tx(db, "bookTitles", "readonly").objectStore("bookTitles");
  const out = new Map();
  for (const id of ids) {
    const row = await promisify(store.get(id));
    if (row && row.title) out.set(id, row.title);
  }
  return out;
}

/**
 * Returns the title to embed in a locator for `identity` (`url#anchor`).
 *
 * The first captured title wins for the lifetime of that location. Without this
 * a page rename would produce a different locator for the same spot, and since
 * `(lemma, bookId, locator)` is unique in the core, the same word would be
 * collected twice.
 */
async function stableTitle(identity, title) {
  const db = await openDb();
  const store = tx(db, "titles", "readwrite").objectStore("titles");
  const existing = await promisify(store.get(identity));
  if (existing) return { title: existing.title, reused: true };
  const record = { identity, title: title || "", capturedAt: Date.now() };
  await promisify(store.put(record));
  return { title: record.title, reused: false };
}

/**
 * Storage adapter handed to the sync layer.
 *
 * The sync code is deliberately unaware of IndexedDB so its merge rules can be
 * unit-tested; this object is the only bridge between the two.
 */
const syncStore = {
  async bookIds() {
    const db = await openDb();
    const rows = await promisify(tx(db, "entries", "readonly").objectStore("entries").getAll());
    const ids = new Set();
    for (const row of rows) {
      if (!row.deletedAt && row.bookId) ids.add(row.bookId);
    }
    return [...ids];
  },

  /** Stores the book titles fetched from the remote index. */
  async applyBookTitles(rows) {
    const db = await openDb();
    const transaction = tx(db, ["bookTitles"], "readwrite");
    const store = transaction.objectStore("bookTitles");
    const now = Date.now();
    for (const row of rows) {
      if (!row || !row.bookId) continue;
      store.put({ bookId: row.bookId, title: row.title || "", updatedAt: now });
    }
    await new Promise((resolve, reject) => {
      transaction.oncomplete = () => resolve();
      transaction.onerror = () => reject(transaction.error);
    });
  },

  async entriesForBook(bookId) {
    const db = await openDb();
    const index = tx(db, "entries", "readonly").objectStore("entries").index("bookId");
    return promisify(index.getAll(bookId));
  },

  /** Applies rows fetched from the remote, including soft deletions. */
  async applyRemoteEntries(entries) {
    const db = await openDb();
    const transaction = tx(db, ["entries", "words"], "readwrite");
    const entriesStore = transaction.objectStore("entries");
    const wordsStore = transaction.objectStore("words");
    for (const entry of entries) {
      entriesStore.put(entry);
      if (!entry.deletedAt) {
        const word = await promisify(wordsStore.get(entry.lemma));
        if (!word || !word.createdAt) {
          wordsStore.put({
            lemma: entry.lemma,
            masteredAt: word ? word.masteredAt : null,
            updatedAt: word ? word.updatedAt : entry.updatedAt,
            createdAt: word ? word.createdAt : entry.createdAt,
          });
        }
      }
    }
    await new Promise((resolve, reject) => {
      transaction.oncomplete = () => resolve();
      transaction.onerror = () => reject(transaction.error);
    });
  },

  async allWordStatuses() {
    const db = await openDb();
    const rows = await promisify(tx(db, "words", "readonly").objectStore("words").getAll());
    return rows.map((row) => ({
      lemma: row.lemma,
      masteredAt: row.masteredAt || null,
      updatedAt: row.updatedAt || 0,
    }));
  },

  async applyRemoteWordStatuses(statuses) {
    const db = await openDb();
    const transaction = tx(db, "words", "readwrite");
    const store = transaction.objectStore("words");
    for (const status of statuses) {
      const existing = await promisify(store.get(status.lemma));
      store.put({
        lemma: status.lemma,
        masteredAt: status.masteredAt || null,
        updatedAt: status.updatedAt || 0,
        createdAt: existing ? existing.createdAt : Date.now(),
      });
    }
    await new Promise((resolve, reject) => {
      transaction.oncomplete = () => resolve();
      transaction.onerror = () => reject(transaction.error);
    });
  },
};

let syncInFlight = null;
/** Set when a pass is requested while another is running. */
let syncAgainRequested = false;
/** Incremented when the configuration is cleared so an in-flight pass cannot write back a result. */
let syncEpoch = 0;

/**
 * Runs a full sync, coalescing concurrent requests.
 *
 * Solves the "collect three words quickly" case: each mutation schedules a sync
 * but only one pass runs at a time. A request that arrives mid-pass is not
 * dropped -- it sets a flag and the pass repeats once it finishes, because a
 * dropped request could be the one carrying a new configuration.
 */
async function runSync() {
  if (syncInFlight) {
    syncAgainRequested = true;
    return syncInFlight;
  }
  const epoch = syncEpoch;
  syncInFlight = (async () => {
    let result;
    do {
      syncAgainRequested = false;
      try {
        result = await syncAll(syncStore);
        if (epoch !== syncEpoch) {
          // Sync was turned off while this pass was running; keep its outcome
          // from resurrecting the last-sync line for a configuration that is gone.
          return { skipped: true, reason: "sync cleared" };
        }
        lastSyncResult = { ...result, at: Date.now() };
        // Push the merged vocabulary to every open tab. Without this a source
        // pulled from a phone only appeared after a manual page reload, which
        // made sync look broken even when it had worked.
        if (!result.skipped) await broadcastCounts();
      } catch (error) {
        lastSyncResult = { error: describeError(error), at: Date.now() };
        throw error;
      }
    } while (syncAgainRequested);
    return result;
  })();
  try {
    return await syncInFlight;
  } finally {
    syncInFlight = null;
    syncAgainRequested = false;
  }
}

let lastSyncResult = null;
let debounceTimer = null;

/** Debounced sync, used after every mutation. */
function scheduleSync() {
  if (debounceTimer) clearTimeout(debounceTimer);
  debounceTimer = setTimeout(() => {
    debounceTimer = null;
    runSync().catch(() => {
      /* surfaced through lastSyncResult */
    });
  }, 2000);
}

/**
 * Periodic sync, so changes made in the mobile apps arrive without waiting for
 * the reader to collect or delete a word first.
 *
 * `chrome.alarms` rather than `setInterval`: MV3 evicts an idle worker after
 * ~30s, which kills a timer, while an alarm wakes the worker back up. 15 minutes
 * is the floor Chrome recommends for anything that is not user-visible; a
 * vocabulary list does not need to be fresher than that, and each pass is a
 * handful of small requests.
 */
const SYNC_ALARM = "vocab-periodic-sync";
const SYNC_PERIOD_MINUTES = 15;

/**
 * (Re)creates the alarm.
 *
 * `create` with the same name replaces the previous alarm, so calling this on
 * every startup and install is safe and keeps the period current after an
 * update.
 */
function ensureSyncAlarm() {
  chrome.alarms.create(SYNC_ALARM, { periodInMinutes: SYNC_PERIOD_MINUTES });
}

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === SYNC_ALARM) {
    runSync().catch(() => {
      /* surfaced through lastSyncResult */
    });
  }
});

/**
 * Resolves a selection against the resident dictionary.
 *
 * Mirrors what the content script used to do locally; the shape returned is the
 * one `wordcard` renders (`lemma`, surface form, entry).
 */
/**
 * True when the generated dictionary index actually carries words.
 *
 * `dict-data.js` is a build artifact, so a fresh clone has a stub with an empty
 * `DICT`. Without this check the failure mode is silent: the selection menu
 * simply never appears and nothing says why.
 */
function dictionaryReady() {
  const data = globalThis.ReaderVocabDictData;
  return Boolean(data && data.DICT && Object.keys(data.DICT).length > 0);
}

if (!dictionaryReady()) {
  console.error(
    "[Reader Vocabulary] The dictionary index is empty. " +
      "Run ./extension/scripts/build.sh, then reload the extension.",
  );
}

function resolveSelection(text) {
  if (!dictionaryReady()) return null;
  const raw = (text || "").trim();
  if (!raw) return null;
  const lemma = globalThis.ReaderVocabDictionary.lemmatize(raw);
  if (!lemma) return null;
  return {
    lemma,
    wordForm: raw,
    entry: globalThis.ReaderVocabDictionary.lookup(lemma),
  };
}

/**
 * Full local vocabulary, for export and for restoring after a reinstall.
 *
 * Uninstalling an extension wipes its IndexedDB, so a user without sync loses
 * everything. Export is the only escape hatch in that case, and it is also what
 * makes the development cycle bearable: reload (button) keeps data, remove +
 * load does not.
 */
async function exportVocabulary() {
  const db = await openDb();
  const entries = await promisify(tx(db, "entries", "readonly").objectStore("entries").getAll());
  const words = await promisify(tx(db, "words", "readonly").objectStore("words").getAll());
  const titles = await promisify(tx(db, "titles", "readonly").objectStore("titles").getAll());
  return {
    format: "reader-vocabulary-export",
    version: 1,
    exportedAt: new Date().toISOString(),
    entries,
    words,
    titles,
  };
}

/**
 * Validates and normalises an export payload.
 *
 * Separated from storage so the rules are testable: a foreign JSON file must be
 * rejected (never treated as "empty book", which would look like data loss), and
 * individual malformed rows are skipped rather than aborting the whole import.
 */
function normalizeImportPayload(payload) {
  if (!payload || payload.format !== "reader-vocabulary-export") {
    throw new Error("not a vocabulary export file");
  }
  const entries = (payload.entries || []).filter((e) => e && e.entryId && e.lemma);
  const words = (payload.words || []).filter((w) => w && w.lemma);
  const titles = (payload.titles || []).filter((t) => t && t.identity);
  return { entries, words, titles };
}

/**
 * Restores an exported payload.
 *
 * Merges rather than replaces: rows are keyed by `entryId` / `lemma` /
 * `identity`, so re-importing the same file is idempotent and importing into a
 * non-empty book adds to it instead of destroying what is there.
 */
async function importVocabulary(payload) {
  const { entries, words, titles } = normalizeImportPayload(payload);
  const db = await openDb();
  const transaction = tx(db, ["entries", "words", "titles"], "readwrite");
  const entriesStore = transaction.objectStore("entries");
  const wordsStore = transaction.objectStore("words");
  const titlesStore = transaction.objectStore("titles");

  for (const entry of entries) entriesStore.put(entry);
  for (const word of words) wordsStore.put(word);
  for (const title of titles) titlesStore.put(title);
  await new Promise((resolve, reject) => {
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error);
  });
  return { entries: entries.length };
}

const HANDLERS = {
  "vocab:card": (msg) => cardData(msg.lemma),
  "vocab:add": async (msg) => {
    const result = await addEntry(msg.payload);
    await broadcastCounts();
    scheduleSync();
    return result;
  },
  "vocab:remove": async (msg) => {
    const result = await removeEntry(msg.entryId);
    await broadcastCounts();
    scheduleSync();
    return result;
  },
  "vocab:mastered": async (msg) => {
    const result = await setMastered(msg.lemma, msg.mastered);
    await broadcastCounts();
    scheduleSync();
    return result;
  },
  "vocab:counts": () => wordCounts(),
  "vocab:wordbook": () => wordbookList(),
  "vocab:export": () => exportVocabulary(),
  "vocab:import": async (msg) => {
    const result = await importVocabulary(msg.payload);
    await broadcastCounts();
    scheduleSync();
    return result;
  },
  "vocab:resolve": (msg) => resolveSelection(msg.text),
  "vocab:title": (msg) => stableTitle(msg.identity, msg.title),
  "vocab:status": () => ({ dictionaryReady: dictionaryReady() }),
  "vocab:syncNow": () => runSync(),
  "vocab:syncStatus": async () => {
    // Only two states exist: active (saved + complete + enabled) or off (no
    // config). Drop legacy disabled/incomplete records so they cannot linger.
    let settings = await loadSettings();
    if (settings && (!settings.enabled || !isSettingsComplete(settings))) {
      await clearSettings();
      settings = null;
      lastSyncResult = null;
    }
    return {
      last: lastSyncResult,
      settings,
      active: await describeActiveTarget(settings),
    };
  },
  // No dynamic `import()` here: it is disallowed in a service worker global
  // scope (w3c/ServiceWorker#1356), which is why saving sync settings threw
  // "import() is disallowed on ServiceWorkerGlobalScope".
  // Verified before it is stored: a configuration that cannot reach the bucket
  // is rejected so the settings page can leave the switch off, instead of
  // failing later on a sync the reader was told would work.
  "vocab:saveSyncSettings": async (msg) => {
    const settings = msg.settings || {};
    if (!settings.enabled) {
      await clearSettings();
      lastSyncResult = null;
      return { saved: true, verified: false };
    }
    const check = await verifySettings(settings);
    if (!check.ok) return { saved: false, verified: false, error: check.error };
    const previousBucket = (lastSyncResult && lastSyncResult.target && lastSyncResult.target.bucket) || "";
    await saveSettings(settings);
    // Sync immediately with the new configuration. A pass already running was
    // started under the old settings and can still be writing to the previous
    // bucket, so wait for it to finish before starting the new one -- otherwise
    // the change looks ignored and both buckets end up with data.
    try {
      if (syncInFlight) await syncInFlight.catch(() => {});
      await runSync();
    } catch {
      /* surfaced through lastSyncResult */
    }
    return {
      saved: true,
      verified: true,
      switched: Boolean(previousBucket) && previousBucket !== settings.bucket,
      active: await describeActiveTarget(),
    };
  },
  // Turning sync off deletes the configuration and the stored secret key.
  "vocab:clearSyncSettings": async () => {
    if (debounceTimer) {
      clearTimeout(debounceTimer);
      debounceTimer = null;
    }
    syncEpoch += 1;
    await clearSettings();
    lastSyncResult = null;
    return { cleared: true };
  },
};

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  const handler = HANDLERS[message && message.type];
  if (!handler) return false;
  // `Promise.resolve` because some handlers are plain functions returning a
  // value (`vocab:status`), and calling `.then` on a non-promise threw on
  // every message from the settings page.
  Promise.resolve()
    .then(() => handler(message))
    .then((result) => sendResponse({ ok: true, result }))
    .catch((error) => sendResponse({ ok: false, error: describeError(error) }));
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

// No popup: the toolbar icon opens the vocabulary book, which is the primary
// surface; settings are one click further in from there.
chrome.action.onClicked.addListener(() => {
  chrome.tabs.create({ url: chrome.runtime.getURL("src/wordbook.html") });
});


chrome.runtime.onStartup?.addListener(() => {
  // No debounce here: nothing user-initiated is competing with this.
  ensureSyncAlarm();
  runSync().catch(() => {
    /* surfaced through lastSyncResult */
  });
});

chrome.runtime.onInstalled.addListener(() => {
  ensureSyncAlarm();
  scheduleSync();
});

