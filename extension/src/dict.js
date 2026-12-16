/**
 * Word eligibility and lemmatisation.
 *
 * P1 ships the pure-JS layer only: the rules that decide whether a selection is
 * a collectible English word, and the suffix-based lemma fallback. The offline
 * ECDICT/Tatoeba lookup lands in P2 behind `lookupDictionary`, which is why the
 * async entry points are already shaped for an out-of-process call.
 */

/** Letters plus the apostrophes and hyphen that English words use. */
const WORD_RE = /^[A-Za-z]+(?:['\u2019\-][A-Za-z]+)*$/;

const MIN_LEN = 2;
const MAX_LEN = 45;

/** True when `text` is a single English word we are willing to offer. */
function isCollectibleWord(text) {
  const trimmed = (text || "").trim();
  if (trimmed.length < MIN_LEN || trimmed.length > MAX_LEN) return false;
  if (!WORD_RE.test(trimmed)) return false;
  // Reject all-caps noise such as "OK" or "API" only when very short; the
  // dictionary ultimately decides, this is just a cheap prefilter.
  if (trimmed.length <= 3 && trimmed === trimmed.toUpperCase() && !/^[A-Z][a-z]/.test(trimmed)) {
    return false;
  }
  return true;
}

const SUFFIX_RULES = [
  [/ies$/, "y"],
  // `lives` -> `life`, `knives` -> `knife`
  [/ves$/, "f"],
  [/ves$/, "fe"],
  [/es$/, ""],
  [/es$/, "e"],
  [/s$/, ""],
  [/ied$/, "y"],
  [/ed$/, ""],
  [/ed$/, "e"],
  [/ing$/, ""],
  [/ing$/, "e"],
  [/er$/, ""],
  [/er$/, "e"],
  [/est$/, ""],
  [/est$/, "e"],
];

/**
 * Candidate base forms for a surface form, most likely first.
 *
 * Mirrors `reader-dict::suffix_candidates`: the exact word wins, then the
 * suffix rules (including the `es` -> `+e` and `ves` -> `fe` rewrites), then
 * doubled-consonant undoubling (`running` -> `run`). The blocked plurals
 * (`ss`/`us`/`is`) match the Rust side so `glass` and `status` stay intact.
 */
function lemmaCandidates(surface) {
  const word = (surface || "").trim().toLowerCase();
  if (!word) return [];
  const out = [word];
  const push = (candidate) => {
    if (candidate.length >= 2 && !out.includes(candidate)) out.push(candidate);
  };

  // Plurals.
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

  // Past tense, participles and comparatives.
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

/** Placeholder until P2 wires the real offline dictionary. */
async function lookupDictionary(_word) {
  return null;
}

/**
 * Resolves a selection to `{ lemma, wordForm }`, or `null` when the word must
 * not be offered. P2 replaces the heuristic with the dictionary's answer.
 */
async function resolveWord(text) {
  if (!isCollectibleWord(text)) return null;
  const wordForm = text.trim();
  const entry = await lookupDictionary(wordForm.toLowerCase());
  if (!entry) return null;
  return { lemma: entry.lemma || wordForm.toLowerCase(), wordForm };
}

// Exposed as a global because content scripts are classic scripts.
self.ReaderVocabDict = { MAX_LEN, MIN_LEN, SUFFIX_RULES, WORD_RE, isCollectibleWord, lemmaCandidates, lookupDictionary, resolveWord };
