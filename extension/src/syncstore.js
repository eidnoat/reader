/**
 * Vocabulary sync against an S3 bucket.
 *
 * Mirrors what the native apps write so a source collected in the browser shows
 * up on a device (and vice versa):
 *
 *   books/web:<host>/state.json   -> { vocabEntries: [...] }
 *   vocab_status.json             -> { words: [...] }
 *
 * WebDAV is intentionally absent. Browsers cannot send `PROPFIND`/`MKCOL` to
 * most WebDAV servers because they do not answer CORS preflights, so S3 is the
 * only backend that actually works from an extension.
 */

import { describeError } from "./errors.js";
import { S3Client } from "./s3.js";
import {
  buildRemoteState,
  buildRemoteWordStatuses,
  mergeVocabEntries,
  mergeWordStatuses,
  readRemoteEntries,
  readRemoteWordStatuses,
} from "./sync.js";

const SETTINGS_KEY = "syncSettings";

/** Reads sync configuration from chrome.storage (never the vocabulary itself). */
export async function loadSettings() {
  const stored = await chrome.storage.local.get(SETTINGS_KEY);
  return stored[SETTINGS_KEY] || null;
}

export async function saveSettings(settings) {
  await chrome.storage.local.set({ [SETTINGS_KEY]: settings });
}

function clientFor(settings) {
  return new S3Client({
    endpoint: settings.endpoint,
    region: settings.region,
    bucket: settings.bucket,
    accessKey: settings.accessKey,
    secretKey: settings.secretKey,
    rootPath: settings.rootPath,
  });
}

const statePath = (bookId) => `books/${bookId}/state.json`;

/**
 * Pushes and pulls one site book's sources.
 *
 * Returns counts so the caller can report something useful; failures surface as
 * thrown errors rather than being swallowed, since a silent sync is worse than a
 * visible one.
 */
export async function syncSiteBook(client, store, bookId) {
  const path = statePath(bookId);
  const remoteRaw = await client.get(path);
  const remoteEntries = readRemoteEntries(remoteRaw ? JSON.parse(remoteRaw) : null);

  const localEntries = await store.entriesForBook(bookId);
  const { merged, localChanged, remoteChanged } = mergeVocabEntries(localEntries, remoteEntries);

  if (localChanged) await store.applyRemoteEntries(merged);
  if (remoteChanged) {
    await client.put(path, JSON.stringify(buildRemoteState(merged)));
  }
  return { bookId, total: merged.length, pulled: localChanged, pushed: remoteChanged };
}

/** Syncs word-level mastery across all books. */
export async function syncWordStatuses(client, store) {
  const remoteRaw = await client.get("vocab_status.json");
  const remoteWords = readRemoteWordStatuses(remoteRaw ? JSON.parse(remoteRaw) : null);
  const localWords = await store.allWordStatuses();

  const { merged, localChanged, remoteChanged } = mergeWordStatuses(localWords, remoteWords);
  if (localChanged) await store.applyRemoteWordStatuses(merged);
  if (remoteChanged) {
    await client.put("vocab_status.json", JSON.stringify(buildRemoteWordStatuses(merged)));
  }
  return { total: merged.length, pulled: localChanged, pushed: remoteChanged };
}

/**
 * Full pass: every site book that exists locally or remotely, then mastery.
 *
 * Remote-only books are included so a fresh browser profile pulls vocabulary it
 * has never seen, which is the whole point of syncing.
 */
export async function syncAll(store, settings = null) {
  const config = settings || (await loadSettings());
  if (!config || !config.enabled) {
    return { skipped: true, reason: "sync disabled" };
  }

  const client = clientFor(config);
  const localBookIds = await store.siteBookIds();
  const remoteBookIds = await client.listSiteBookIds();
  const allBookIds = [...new Set([...localBookIds, ...remoteBookIds])];

  const books = [];
  const failures = [];
  for (const bookId of allBookIds) {
    try {
      books.push(await syncSiteBook(client, store, bookId));
    } catch (error) {
      failures.push({ bookId, error: describeError(error) });
    }
  }

  let statuses = null;
  try {
    statuses = await syncWordStatuses(client, store);
  } catch (error) {
    failures.push({ bookId: "vocab_status.json", error: describeError(error) });
  }

  return { skipped: false, books, statuses, failures };
}
