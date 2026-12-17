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

/** Removes the whole sync configuration, including the stored secret key. */
export async function clearSettings() {
  await chrome.storage.local.remove(SETTINGS_KEY);
}

/**
 * Required fields for an active S3 configuration.
 *
 * Bucket is excluded: an empty one means the default (`effective_s3_bucket`).
 */
export function isSettingsComplete(settings) {
  if (!settings) return false;
  return Boolean(
    String(settings.endpoint || "").trim() &&
      String(settings.accessKey || "").trim() &&
      String(settings.secretKey || "").trim(),
  );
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
 * Checks a sync configuration without saving it.
 *
 * Saving used to store whatever was typed, so a typo in the endpoint or a wrong
 * secret only surfaced later as failed syncs. The settings page now refuses to
 * save an unreachable configuration and leaves the switch off.
 */
/**
 * The configuration currently in effect, for display.
 *
 * The settings page shows this after a save so a refused change is obvious:
 * the old bucket stays listed even though the form shows the new one.
 */
export async function describeActiveTarget(settings = null) {
  const config = settings || (await loadSettings());
  if (!config || !config.enabled || !isSettingsComplete(config)) return null;
  return {
    endpoint: config.endpoint || "",
    bucket: config.bucket || "",
    prefix: config.rootPath || "",
  };
}

export async function verifySettings(settings) {
  let client;
  try {
    client = clientFor(settings);
  } catch (error) {
    return { ok: false, error: String(error.message || error) };
  }
  try {
    const read = await client.testConnection();
    if (!read.ok) return { ok: false, error: describeS3Failure(read) };
    const write = await client.testWrite();
    if (!write.ok) {
      return {
        ok: false,
        error: write.error || `Write check failed. ${describeS3Failure(write)}`,
      };
    }
    return { ok: true };
  } catch (error) {
    return { ok: false, error: explainNetworkError(error) };
  }
}

/** Turns an S3 error response into something a reader can act on. */
function describeS3Failure(result) {
  const detail = (result.body || "").replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim();
  switch (result.status) {
    case 401:
    case 403:
      return `Access denied (HTTP ${result.status}). Check the access key, secret key and bucket permissions.`;
    case 404:
      return "Bucket or prefix not found (HTTP 404). Check the bucket name and endpoint.";
    case 301:
    case 400:
      return `Wrong region for this bucket (HTTP ${result.status}).${detail ? ` ${detail}` : ""}`;
    default:
      return `HTTP ${result.status}${detail ? `: ${detail.slice(0, 160)}` : ""}`;
  }
}

/** CORS shows up as an opaque network failure, so name it explicitly. */
function explainNetworkError(error) {
  const message = String((error && error.message) || error);
  if (/Failed to fetch|NetworkError|Load failed/i.test(message)) {
    return (
      "Could not reach the bucket. Check the bucket's CORS policy: allow GET, PUT and DELETE " +
      "from this extension, allow the authorization, x-amz-content-sha256, x-amz-date, " +
      "content-type, if-match and if-none-match headers, and expose the ETag response header."
    );
  }
  return message;
}

/**
 * Pushes and pulls one site book's sources.
 *
 * Returns counts so the caller can report something useful; failures surface as
 * thrown errors rather than being swallowed, since a silent sync is worse than a
 * visible one.
 */
const MAX_SYNC_RETRIES = 3;
const MAX_SYNC_WORKERS = 4;

async function runBounded(items, limit, worker) {
  const results = new Array(items.length);
  let next = 0;
  const run = async () => {
    for (;;) {
      const index = next;
      next += 1;
      if (index >= items.length) return;
      results[index] = await worker(items[index], index);
    }
  };
  const size = Math.min(limit, items.length);
  await Promise.all(Array.from({ length: size }, run));
  return results;
}

/** Preconditions for writing over the version just read. */
function writeCondition(remote) {
  if (remote.status === "notFound") return { ifNoneMatch: "*" };
  const etag = remote.etag || "";
  // HTTP If-Match uses strong comparison; a weak ETag can never satisfy it.
  // The native client strips W/ only for cache comparison and writes
  // unconditionally, so fall back to the same behavior for weak tags.
  if (remote.status === "found" && etag && !/^W\//i.test(etag.trim())) {
    return { ifMatch: etag };
  }
  return {};
}

/**
 * Sends one conditional PUT, falling back once to an unconditional write when
 * an older bucket CORS policy rejects the If-Match/If-None-Match preflight.
 */
async function putWithCondition(client, path, body, condition) {
  try {
    await client.put(path, body, "application/json", condition);
  } catch (error) {
    // 412 means the object genuinely changed: let the retry loop re-read and
    // merge. Any other failure with conditional headers (CORS preflight
    // rejection, an S3-compatible server that rejects If-Match) gets one
    // unconditional retry so sync is not blocked by optional protection.
    if (error && error.preconditionFailed) throw error;
    if (Object.keys(condition).length === 0) throw error;
    await client.put(path, body, "application/json");
  }
}

export async function syncSiteBook(client, store, bookId) {
  const path = statePath(bookId);
  let pulled = false;
  let pushed = false;
  let rejectedCondition = null;
  for (let attempt = 0; attempt < MAX_SYNC_RETRIES; attempt += 1) {
    const remote = await client.getWithEtag(path);
    const remoteRaw = remote.status === "found" ? remote.body : null;
    const remoteState = remoteRaw ? JSON.parse(remoteRaw) : null;
    const remoteEntries = readRemoteEntries(remoteState);

    const localEntries = await store.entriesForBook(bookId);
    const { merged, localChanged, remoteChanged } = mergeVocabEntries(localEntries, remoteEntries);

    if (localChanged) {
      await store.applyRemoteEntries(merged);
      pulled = true;
    }
    if (remoteChanged) {
      // Carry through the rest of the book's state: progress, notes and reading
      // preferences live in the same file, and replacing it wholesale would wipe
      // them. Site books happen to hold only vocabulary, real books do not.
      const payload = JSON.stringify(buildRemoteState(merged, remoteState));
      const condition = writeCondition(remote);
      const conditionKey = JSON.stringify(condition);
      if (rejectedCondition !== null && rejectedCondition === conditionKey) {
        // The remote ETag did not change but the server still rejected this
        // exact precondition; its If-Match semantics are incompatible.
        await client.put(path, payload, "application/json");
        pushed = true;
      } else {
        try {
          await putWithCondition(client, path, payload, condition);
          pushed = true;
        } catch (error) {
          if (error && error.preconditionFailed) {
            if (attempt < MAX_SYNC_RETRIES - 1) {
              rejectedCondition = conditionKey;
              continue;
            }
            await client.put(path, payload, "application/json");
            pushed = true;
          } else {
            throw error;
          }
        }
      }
    }
    return { bookId, total: merged.length, pulled, pushed };
  }
  throw new Error(`S3 sync ${path}: could not acquire a consistent version`);
}

/** Syncs word-level mastery across all books. */
export async function syncWordStatuses(client, store) {
  const path = "vocab_status.json";
  let pulled = false;
  let pushed = false;
  let rejectedCondition = null;
  for (let attempt = 0; attempt < MAX_SYNC_RETRIES; attempt += 1) {
    const remote = await client.getWithEtag(path);
    const remoteRaw = remote.status === "found" ? remote.body : null;
    const remoteWords = readRemoteWordStatuses(remoteRaw ? JSON.parse(remoteRaw) : null);
    const localWords = await store.allWordStatuses();

    const { merged, localChanged, remoteChanged } = mergeWordStatuses(localWords, remoteWords);
    if (localChanged) {
      await store.applyRemoteWordStatuses(merged);
      pulled = true;
    }
    if (remoteChanged) {
      const payload = JSON.stringify(buildRemoteWordStatuses(merged));
      const condition = writeCondition(remote);
      const conditionKey = JSON.stringify(condition);
      if (rejectedCondition !== null && rejectedCondition === conditionKey) {
        await client.put(path, payload, "application/json");
        pushed = true;
      } else {
        try {
          await putWithCondition(client, path, payload, condition);
          pushed = true;
        } catch (error) {
          if (error && error.preconditionFailed) {
            if (attempt < MAX_SYNC_RETRIES - 1) {
              rejectedCondition = conditionKey;
              continue;
            }
            await client.put(path, payload, "application/json");
            pushed = true;
          } else {
            throw error;
          }
        }
      }
    }
    return { total: merged.length, pulled, pushed };
  }
  throw new Error(`S3 sync ${path}: could not acquire a consistent version`);
}

/**
 * Full pass: every site book that exists locally or remotely, then mastery.
 *
 * Remote-only books are included so a fresh browser profile pulls vocabulary it
 * has never seen, which is the whole point of syncing.
 */
export async function syncAll(store, settings = null) {
  // Read the configuration at the moment the pass starts, never from a caller's
  // captured copy: a pass that began before a settings change must not keep
  // writing to the previous bucket.
  const config = settings || (await loadSettings());
  if (!config || !config.enabled || !isSettingsComplete(config)) {
    return { skipped: true, reason: "sync disabled" };
  }

  const client = clientFor(config);
  const localBookIds = await store.bookIds();
  const remoteBookIds = await client.listBookIds();
  const allBookIds = [...new Set([...localBookIds, ...remoteBookIds])];

  const books = [];
  const failures = [];
  const bookResults = await runBounded(allBookIds, MAX_SYNC_WORKERS, async (bookId) => {
    try {
      return { result: await syncSiteBook(client, store, bookId) };
    } catch (error) {
      return { failure: { bookId, error: describeError(error) } };
    }
  });
  for (const outcome of bookResults) {
    if (outcome.failure) failures.push(outcome.failure);
    else if (outcome.result) books.push(outcome.result);
  }

  let statuses = null;
  try {
    statuses = await syncWordStatuses(client, store);
  } catch (error) {
    failures.push({ bookId: "vocab_status.json", error: describeError(error) });
  }

  // Book titles for citing sources collected in the app: without them a word
  // from a real book would be labelled with its id.
  let titles = 0;
  try {
    const raw = await client.get("index.json");
    if (raw) {
      const index = JSON.parse(raw);
      const list = (Array.isArray(index && index.books) ? index.books : [])
        .filter((book) => book && book.bookId)
        .map((book) => ({ bookId: book.bookId, title: book.title || "" }));
      if (list.length && typeof store.applyBookTitles === "function") {
        await store.applyBookTitles(list);
        titles = list.length;
      }
    }
  } catch (error) {
    failures.push({ bookId: "index.json", error: describeError(error) });
  }

  // Which bucket this pass actually talked to. Saving a new configuration used
  // to trigger a sync that could still report a previous run, leaving no way to
  // tell "it wrote to the old bucket" from "it did not write yet".
  const target = {
    endpoint: config.endpoint,
    bucket: config.bucket,
    prefix: config.rootPath || "",
  };
  return { skipped: false, target, books, statuses, titles, failures };
}
