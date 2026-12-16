/**
 * Browser locator construction and parsing.
 *
 * The wire format is fixed by the Rust core (`reader-model::vocab`):
 *
 *     web|<canonical_url>|<anchor_hash>|<title>
 *
 * Rules that the Rust parser relies on:
 *  - exactly four `|`-separated segments, `splitn(4, '|')` on the Rust side;
 *  - the URL never contains a raw `|` (URL serialization percent-encodes it);
 *  - the title never contains a raw `|` (we substitute a full-width bar);
 *  - the title may be empty, in which case the card falls back to the URL path.
 */

const WEB_LOCATOR_PREFIX = "web|";

/** Query parameters that never affect which page a source belongs to. */
const TRACKING_PARAMS = new Set([
  "fbclid",
  "gclid",
  "gclsrc",
  "mc_cid",
  "mc_eid",
  "ref",
  "ref_src",
  "spm",
  "from",
]);

/** Pixel/telemetry params that also change per visit. */
const TRACKING_PREFIXES = ["utm_", "share_"];

/**
 * Strips tracking noise so the same article always yields the same URL.
 * Order matters and is mirrored in the technical design document.
 */
function canonicalizeUrl(rawUrl) {
  let url;
  try {
    url = new URL(rawUrl);
  } catch {
    return null;
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") return null;

  url.protocol = url.protocol.toLowerCase();
  url.hostname = url.hostname.toLowerCase().replace(/^www\./, "");

  const kept = [];
  for (const [key, value] of url.searchParams) {
    const lower = key.toLowerCase();
    if (TRACKING_PARAMS.has(lower)) continue;
    if (TRACKING_PREFIXES.some((p) => lower.startsWith(p))) continue;
    kept.push([key, value]);
  }
  // Sorting keeps equivalent URLs identical even when query order differs.
  kept.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));

  url.search = "";
  for (const [key, value] of kept) url.searchParams.append(key, value);
  url.hash = "";

  // Trailing slashes are noise, except for the root path itself.
  if (url.pathname.length > 1 && url.pathname.endsWith("/")) {
    url.pathname = url.pathname.replace(/\/+$/, "");
  }
  return url.toString();
}

/** The host used as the site-book id suffix, e.g. `medium.com`. */
function siteHost(canonicalUrl) {
  try {
    return new URL(canonicalUrl).hostname.toLowerCase().replace(/^www\./, "");
  } catch {
    return "";
  }
}

/** `web:<host>` — the `book_id` of the virtual site book. */
function siteBookId(canonicalUrl) {
  const host = siteHost(canonicalUrl);
  return host ? `web:${host}` : "";
}

/** FNV-1a 32-bit, matching the design doc's paragraph anchor. */
function fnv1a32(text) {
  let hash = 0x811c9dc5;
  for (let i = 0; i < text.length; i += 1) {
    hash ^= text.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return hash >>> 0;
}

function normalizeWhitespace(text) {
  return text.replace(/\s+/g, " ").trim();
}

const PARAGRAPH_SELECTOR = "p, li, blockquote, h1, h2, h3, h4, h5, h6, td, dd";

/**
 * Stable anchor for the paragraph containing a selection.
 *
 * Character offsets rot as soon as the page reflows, so the anchor is derived
 * from the paragraph text instead.
 */
function paragraphAnchor(node) {
  let element = node && node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
  const paragraph = element && element.closest ? element.closest(PARAGRAPH_SELECTOR) : null;
  const source = paragraph || element;
  const text = normalizeWhitespace(source ? source.textContent || "" : "");
  if (!text) return "p0";
  return `p${fnv1a32(text.slice(0, 512)).toString(16).padStart(8, "0")}`;
}

/** Titles are display data; keep them one segment and reasonably short. */
function sanitizeTitle(title) {
  const cleaned = normalizeWhitespace(title || "").replace(/\|/g, "\uff5c");
  return cleaned.slice(0, 200);
}

function buildWebLocator({ canonicalUrl, anchor, title }) {
  return `${WEB_LOCATOR_PREFIX}${canonicalUrl}|${anchor}|${sanitizeTitle(title)}`;
}

/** Splits any locator; returns `null` when it is not a browser source. */
function parseWebLocator(locator) {
  if (typeof locator !== "string" || !locator.startsWith(WEB_LOCATOR_PREFIX)) return null;
  const rest = locator.slice(WEB_LOCATOR_PREFIX.length);
  const parts = rest.split("|");
  if (parts.length < 2) return null;
  return {
    url: parts[0],
    anchor: parts[1] || "",
    title: parts.slice(2).join("|"),
  };
}

/** Path portion used as the citation tail when no title was captured. */
function urlPathLabel(canonicalUrl) {
  try {
    const { pathname } = new URL(canonicalUrl);
    return pathname.replace(/^\/+/, "").replace(/\/+$/, "");
  } catch {
    return "";
  }
}

const SENTENCE_END = /[.!?\u3002\uff01\uff1f]/;

/**
 * Widens a selection inside `text` to its enclosing sentence, plus a bounded
 * context window, and reports UTF-16 offsets into the returned window.
 *
 * Pure so it can be unit-tested without a DOM; `content.js` feeds it the
 * paragraph's `textContent` and the offsets measured inside that paragraph.
 */
/** Longest sentence stored as a source, matching the core's 500-char cap. */
const MAX_SENTENCE_CHARS = 500;

function sentenceWindow(text, start, end, radius) {
  if (start > end || end > text.length) {
    return { contextText: null, contextStart: null, contextEnd: null, sentence: null };
  }
  let sentenceStart = start;
  while (sentenceStart > 0 && !SENTENCE_END.test(text[sentenceStart - 1])) sentenceStart -= 1;
  // Skip the whitespace that separated the previous sentence's terminator.
  while (sentenceStart < start && /\s/.test(text[sentenceStart])) sentenceStart += 1;
  let sentenceEnd = end;
  while (sentenceEnd < text.length && !SENTENCE_END.test(text[sentenceEnd])) sentenceEnd += 1;
  if (sentenceEnd < text.length) sentenceEnd += 1; // include the terminator

  const windowStart = Math.max(0, Math.min(sentenceStart, start - radius));
  const windowEnd = Math.min(text.length, Math.max(sentenceEnd, end + radius));

  return {
    contextText: text.slice(windowStart, windowEnd),
    contextStart: start - windowStart,
    contextEnd: end - windowStart,
    // The stored source sentence, not the padded window: the native apps run
    // `sentence_at_utf16` over the context, and we bypass that path entirely by
    // writing to IndexedDB, so the sentence has to be cut here instead.
    sentence: text.slice(sentenceStart, sentenceEnd).trim().slice(0, MAX_SENTENCE_CHARS),
  };
}

// Exposed as a global because content scripts are classic scripts.
globalThis.ReaderVocabLocator = { MAX_SENTENCE_CHARS, sentenceWindow, PARAGRAPH_SELECTOR, TRACKING_PARAMS, TRACKING_PREFIXES, WEB_LOCATOR_PREFIX, buildWebLocator, canonicalizeUrl, fnv1a32, normalizeWhitespace, paragraphAnchor, parseWebLocator, sanitizeTitle, siteBookId, siteHost, urlPathLabel };
