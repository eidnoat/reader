/* global ReaderVocabDictData */
/**
 * Offline dictionary lookups.
 *
 * This is a faithful port of `reader-dict`, so a word resolves to the same
 * lemma in the browser as it does in the native apps:
 *
 *   1. an independent headword wins outright (`found`, `rose`, `left`, `saw`);
 *   2. otherwise the reverse index picks the most frequent lemma
 *      (`ran` -> `run`, and `lives` -> `life` because `life` ranks above `live`);
 *   3. otherwise minimal suffix heuristics, validated against the headword table.
 *
 * The data comes from `build-dict-index.py`, which pre-sorts each form's lemma
 * list by rank so step 2 is a plain array read.
 */

const MAX_WORD_LEN = 45;

const DATA = globalThis.ReaderVocabDictData || { DICT: {}, FORMS: {} };
const DICT = DATA.DICT;
const FORMS = DATA.FORMS;

/** Characters trimmed from both ends before normalising. */
const TRIM_CHARS = new Set([
  "'",
  '"',
  "\u201c",
  "\u201d",
  "\u2018",
  "\u2019",
  "\u00ab",
  "\u00bb",
  "(",
  ")",
  "[",
  "]",
  "{",
  "}",
  "\u2026",
  "\u2014",
  "\u2013",
  ".",
  ",",
  ";",
  ":",
  "!",
  "?",
]);

function collapseWhitespace(input) {
  if (!/[\s]/.test(input.replace(/ /g, ""))) return input.replace(/ {2,}/g, " ");
  return input.replace(/\s+/g, " ").trim();
}

/**
 * Normalises a raw selection the way `normalize_word` does.
 *
 * Returns `null` when the text is not a single English word: digits, CJK,
 * punctuation and whitespace inside the word all disqualify it.
 */
function normalizeWord(raw) {
  if (typeof raw !== "string") return null;
  const collapsed = collapseWhitespace(raw);
  let start = 0;
  let end = collapsed.length;
  while (start < end && (/\s/.test(collapsed[start]) || TRIM_CHARS.has(collapsed[start]))) {
    start += 1;
  }
  while (end > start && (/\s/.test(collapsed[end - 1]) || TRIM_CHARS.has(collapsed[end - 1]))) {
    end -= 1;
  }
  const trimmed = collapsed.slice(start, end);
  if (!trimmed || [...trimmed].length > MAX_WORD_LEN) return null;

  let out = "";
  for (const ch of trimmed) {
    if (/[A-Za-z]/.test(ch)) out += ch.toLowerCase();
    else if (ch === "-" || ch === "'" || ch === "\u2019" || ch === " ") out += ch;
    else return null;
  }
  if (!/[A-Za-z]/.test(out)) return null;
  return out;
}

/** Candidate spellings for a raw selection, most specific first. */
function candidateForms(raw) {
  const normalized = normalizeWord(raw);
  if (!normalized) return [];
  if (!normalized.includes(" ")) return [normalized];
  const whole = [normalized];
  const last = normalized.split(" ").filter(Boolean).pop();
  if (last && last !== normalized) whole.push(last);
  return whole;
}

/** True when the headword table contains `word`. */
function containsWord(word) {
  return Object.prototype.hasOwnProperty.call(DICT, word);
}

/**
 * Suffix fallbacks, mirroring `reader-dict::suffix_candidates`.
 *
 * Every candidate must still be validated against the headword table by the
 * caller, so over-generating here is safe.
 */
function suffixCandidates(word) {
  const out = [];
  const push = (candidate) => {
    if (candidate.length >= 2 && !out.includes(candidate)) out.push(candidate);
  };

  if (word.endsWith("ies")) push(`${word.slice(0, -3)}y`);
  if (word.endsWith("ves")) {
    push(`${word.slice(0, -3)}f`);
    push(`${word.slice(0, -3)}fe`);
  }
  if (word.endsWith("es")) {
    push(word.slice(0, -2));
    push(`${word.slice(0, -2)}e`);
  }
  if (word.endsWith("s") && !/(ss|us|is)$/.test(word)) push(word.slice(0, -1));

  if (word.endsWith("ied")) push(`${word.slice(0, -3)}y`);
  for (const suffix of ["ed", "ing", "est", "er"]) {
    if (!word.endsWith(suffix)) continue;
    const stem = word.slice(0, -suffix.length);
    push(stem);
    push(`${stem}e`);
    if (/([b-df-hj-np-tv-z])\1$/.test(stem)) push(stem.slice(0, -1));
  }
  return out;
}

/** Resolves any word form to its lemma, or `null` when not collectible. */
function lemmatize(raw) {
  for (const candidate of candidateForms(raw)) {
    if (containsWord(candidate)) return candidate;
    const viaForm = FORMS[candidate];
    if (viaForm && viaForm.length) return viaForm[0];
    for (const stem of suffixCandidates(candidate)) {
      if (containsWord(stem)) return stem;
    }
  }
  return null;
}

/**
 * Dictionary entry for a headword.
 *
 * Shape matches `DictEntry` on the Rust side:
 * `{ word, phonetic, senses: [{ pos, meanings }], examples: [{ en, zh }] }`.
 */
function splitEmbeddedPos(meaning) {
  const match = typeof meaning === "string" ? meaning.match(/^([A-Za-z]{1,5}\.)\s+(.+)$/) : null;
  return match ? { pos: match[1], meaning: match[2] } : null;
}

/**
 * Normalises `other` senses whose meaning still starts with a part-of-speech
 * marker such as `a. 用砖做的` (ECDICT sometimes writes `a.` instead of `adj.`).
 * Keeping that prefix inside the meaning made it inherit the meaning colour
 * instead of the muted `.pos` colour used by `n.` / `vt.` senses.
 */
function normalizeSenses(senses) {
  const out = [];
  for (const [pos, meanings] of senses || []) {
    if (pos && pos !== "other") {
      out.push({ pos, meanings: meanings || [] });
      continue;
    }
    for (const meaning of meanings || []) {
      if (!meaning) continue;
      const split = splitEmbeddedPos(meaning);
      out.push(
        split
          ? { pos: split.pos, meanings: [split.meaning] }
          : { pos: "", meanings: [meaning] },
      );
    }
  }
  return out;
}

function lookup(word) {
  const normalized = normalizeWord(word) || (typeof word === "string" ? word.trim().toLowerCase() : "");
  const row = DICT[normalized];
  if (!row) return null;
  const [phonetic, senses, examples] = row;
  return {
    word: normalized,
    phonetic: phonetic || null,
    senses: normalizeSenses(senses),
    examples: (examples || []).map(([en, zh]) => ({ en, zh })),
  };
}

let reverseIndex = null;

/**
 * Every surface form of a lemma, including the lemma itself.
 *
 * Built lazily and cached: the marker pass calls this once per collected lemma
 * on every page load, and scanning all 30k form entries each time would stall
 * the render. Service workers come back cold, which is why this is lazy rather
 * than an up-front module-level build.
 */
function formsForLemma(lemma) {
  if (!reverseIndex) {
    reverseIndex = new Map();
    for (const [form, lemmas] of Object.entries(FORMS)) {
      for (const lem of lemmas) {
        let forms = reverseIndex.get(lem);
        if (!forms) {
          forms = new Set([lem]);
          reverseIndex.set(lem, forms);
        }
        forms.add(form);
      }
    }
  }
  const forms = reverseIndex.get(lemma);
  return forms ? [...forms] : [lemma];
}

globalThis.ReaderVocabDictionary = {
  normalizeWord,
  candidateForms,
  suffixCandidates,
  lemmatize,
  lookup,
  normalizeSenses,
  formsForLemma,
  containsWord,
};
