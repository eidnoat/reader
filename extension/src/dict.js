/* global ReaderVocabDictionary */
/**
 * Word eligibility.
 *
 * Deciding whether a selection is a collectible English word is now entirely the
 * dictionary's job, which is what the native apps do: if `lemmatize` cannot
 * resolve the text to a headword, the word is not offered. That is stricter and
 * more correct than the regex prefilter this module used to carry, because it
 * rejects typos (`ubiquitouss`) and accepts real words the regex would miss.
 */

const MIN_LEN = 2;
const MAX_LEN = 45;

/** Cheap structural check, kept as a guard before touching the index. */
const WORD_SHAPE = /^[A-Za-z]+(?:['\u2019-][A-Za-z]+)*$/;

/**
 * Resolves a raw selection to `{ lemma, wordForm, entry }`, or `null` when the
 * word must not be offered.
 *
 * `entry` is the headword's dictionary record (phonetic, senses, examples) and
 * may be `null` for inflected forms whose lemma is known but whose own row is
 * absent; the card then shows just the lemma.
 */
function resolveWord(text) {
  const raw = (text || "").trim();
  if (raw.length < MIN_LEN || raw.length > MAX_LEN) return null;
  if (!WORD_SHAPE.test(raw)) return null;

  const lemma = ReaderVocabDictionary.lemmatize(raw);
  if (!lemma) return null;

  return {
    lemma,
    wordForm: raw,
    entry: ReaderVocabDictionary.lookup(lemma),
  };
}

/** True when the selection would produce a card. */
function isCollectibleWord(text) {
  return resolveWord(text) !== null;
}

self.ReaderVocabDict = {
  MIN_LEN,
  MAX_LEN,
  WORD_SHAPE,
  resolveWord,
  isCollectibleWord,
};
