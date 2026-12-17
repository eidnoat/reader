/* global chrome */
/**
 * Word eligibility for the content script.
 *
 * The dictionary itself (5.5 MB of headwords) lives in the service worker:
 * injecting it into `content_scripts` would make every tab parse its own copy
 * and hold tens of MB resident. This module only keeps the cheap structural
 * guard and asks the worker for the answer.
 */

const MIN_LEN = 2;
const MAX_LEN = 45;

/** Cheap structural check, kept as a guard before the round trip. */
const WORD_SHAPE = /^[A-Za-z]+(?:['\u2019-][A-Za-z]+)*$/;

/** A worker that is mid-restart answers with this rather than a reply. */
const NO_RECEIVER = /Receiving end does not exist|message port closed/i;

/**
 * Sends a message, retrying once when the worker was simply not awake.
 *
 * MV3 workers are evicted after ~30 s idle, so the first message after a pause
 * routinely fails while the worker boots. Treating that as "not a word" made
 * the menu silently never appear, which is indistinguishable from a broken
 * extension.
 */
async function askWorker(message) {
  let lastError = null;
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      return await chrome.runtime.sendMessage(message);
    } catch (error) {
      lastError = error;
      if (!NO_RECEIVER.test(String(error))) throw error;
      await new Promise((resolve) => setTimeout(resolve, 80));
    }
  }
  throw lastError;
}

/**
 * Asks the service worker to resolve a selection.
 *
 * Returns `{ lemma, wordForm, entry }`, or `null` when the word is genuinely
 * not collectible. Throws when the worker cannot be reached, so the caller can
 * tell "no" apart from "could not ask".
 */
async function resolveWord(text) {
  const raw = (text || "").trim();
  if (raw.length < MIN_LEN || raw.length > MAX_LEN) return null;
  if (!WORD_SHAPE.test(raw)) return null;

  const response = await askWorker({ type: "vocab:resolve", text: raw });
  if (!response) return null;
  if (!response.ok) throw new Error(response.error || "background error");
  return response.result;
}

/** True when the selection would produce a card. */
async function isCollectibleWord(text) {
  return (await resolveWord(text)) !== null;
}

// Deliberately not exported: `askWorker` and `resolveWord` are plain top-level
// function declarations, so re-exporting them would collide with any content
// script that destructures the same name. Everything a caller needs goes
// through the namespace below.
globalThis.ReaderVocabDict = {
  MIN_LEN,
  MAX_LEN,
  WORD_SHAPE,
  resolveWord,
  isCollectibleWord,
  askWorkerViaNamespace: (message) => askWorker(message),
};
