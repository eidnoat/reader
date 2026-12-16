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

/** Cheap structural check, kept as a guard before touching the network. */
const WORD_SHAPE = /^[A-Za-z]+(?:['\u2019-][A-Za-z]+)*$/;

/**
 * Asks the service worker to resolve a selection.
 *
 * Returns `{ lemma, wordForm, entry }` or `null`. Async because it crosses a
 * process boundary; callers already `await` it.
 */
async function resolveWord(text) {
  const raw = (text || "").trim();
  if (raw.length < MIN_LEN || raw.length > MAX_LEN) return null;
  if (!WORD_SHAPE.test(raw)) return null;

  try {
    const response = await chrome.runtime.sendMessage({ type: "vocab:resolve", text: raw });
    if (!response || !response.ok) return null;
    return response.result;
  } catch {
    // Worker asleep or unreachable: decline rather than offering a broken card.
    return null;
  }
}

/** True when the selection would produce a card. */
async function isCollectibleWord(text) {
  return (await resolveWord(text)) !== null;
}

globalThis.ReaderVocabDict = {
  MIN_LEN,
  MAX_LEN,
  WORD_SHAPE,
  resolveWord,
  isCollectibleWord,
};
