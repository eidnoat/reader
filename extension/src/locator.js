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
/**
 * Multi-label public suffixes that would otherwise be mistaken for a site.
 *
 * A full Public Suffix List is ~90 KB and changes weekly; this covers the
 * ccTLD second levels people actually read on. Everything else falls back to
 * "last two labels", which is right for `.com`, `.org`, `.io`, `.dev`, ...
 */
const MULTI_LABEL_SUFFIXES = new Set([
  "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk", "ltd.uk", "plc.uk",
  "com.au", "net.au", "org.au", "edu.au", "gov.au",
  "co.jp", "or.jp", "ne.jp", "ac.jp", "go.jp",
  "co.nz", "net.nz", "org.nz", "govt.nz",
  "co.za", "org.za", "net.za",
  "com.br", "net.br", "org.br",
  "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
  "com.hk", "org.hk", "net.hk",
  "com.tw", "org.tw", "net.tw",
  "co.kr", "or.kr",
  "co.in", "net.in", "org.in",
  "com.sg", "com.my", "com.tr", "com.mx", "com.ar", "com.pl",
  "co.il", "co.id", "co.th", "com.vn",
]);

/** Hosts that host unrelated sites under a shared label (`user.github.io`). */
const SHARED_HOSTING_SUFFIXES = new Set([
  "github.io",
  "gitlab.io",
  "blogspot.com",
  "substack.com",
  "wordpress.com",
  "vercel.app",
  "netlify.app",
  "pages.dev",
  "workers.dev",
  "herokuapp.com",
  "azurewebsites.net",
  "appspot.com",
  "neocities.org",
  "tumblr.com",
  "medium.com",
  "notion.site",
  "readthedocs.io",
  "web.app",
]);

/**
 * Site key for a URL: the registrable domain, i.e. one site book per site.
 *
 * `en.wikipedia.org` and `zh.wikipedia.org` are the same site and must share a
 * book, so a naive "keep the last two labels" is not enough; the rules below
 * fold subdomains down to the registered domain:
 *
 *   en.wikipedia.org  -> wikipedia.org
 *   blog.example.co.uk -> example.co.uk
 *   user.github.io    -> kept whole, because every user is a separate site
 */
function siteHost(canonicalUrl) {
  let hostname;
  try {
    hostname = new URL(canonicalUrl).hostname.toLowerCase();
  } catch {
    return "";
  }
  hostname = hostname.replace(/\.$/, "");
  if (!hostname) return "";
  // `canonicalizeUrl` already drops `www.`, but this helper is also called with
  // raw hosts, and `www.example.com` is three labels, so strip it here too.
  if (hostname.startsWith("www.") && hostname.split(".").length > 2) {
    hostname = hostname.slice(4);
  }
  const labels = hostname.split(".");
  if (labels.length <= 2) return hostname;

  // Shared hosting: the label under the suffix identifies the site itself.
  for (const suffix of SHARED_HOSTING_SUFFIXES) {
    if (hostname === suffix) return hostname;
    if (hostname.endsWith(`.${suffix}`)) {
      const prefix = hostname.slice(0, -suffix.length - 1);
      const owner = prefix.split(".").pop();
      if (owner) return `${owner}.${suffix}`;
    }
  }

  // Registrable domain: suffix may be one or two labels.
  const lastTwo = labels.slice(-2).join(".");
  const suffixLength = MULTI_LABEL_SUFFIXES.has(lastTwo) ? 3 : 2;
  if (labels.length <= suffixLength) return hostname;
  return labels.slice(-suffixLength).join(".");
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

/**
 * Anchor for the sentence containing the selection, not the whole paragraph.
 *
 * Paragraph-level anchors made every word inside a long `<p>` resolve to the
 * same place: collecting "the" in the first sentence marked "the" anywhere else
 * in the same paragraph as already collected, and the card showed the first
 * sentence's source. The card stores one sentence per source, so the sentence is
 * what identifies it.
 *
 * `text` is the paragraph's text and `start`/`end` are the selection's offsets
 * inside it, exactly as `sentenceWindow` takes them.
 */
function sentenceAnchor(text, start, end) {
  if (typeof text !== "string" || start < 0 || end > text.length || end < start) {
    return "p0";
  }
  const span = sentenceSpan(text, start, end);
  const sentence = normalizeWhitespace(text.slice(span.start, span.end));
  if (!sentence) return "p0";

  // A source is one sentence on one page. Hashing the paragraph (the original
  // bug) collapsed every word in a long <p> into a single source, so collecting
  // "the" in the first sentence marked the whole paragraph collected.
  //
  // Identical sentences are deliberately the same source, wherever they appear:
  // a reused quote or boilerplate line is the same context, and treating it as
  // new each time would fill the card with duplicates that read identically.
  return `p${fnv1a32(sentence.slice(0, 512)).toString(16).padStart(8, "0")}`;
}

/** Sentence boundaries around `[start, end)` inside `text`. */
function sentenceSpan(text, start, end) {
  let sentenceStart = start;
  while (sentenceStart > 0 && !SENTENCE_END.test(text[sentenceStart - 1])) sentenceStart -= 1;
  let sentenceEnd = end;
  while (sentenceEnd < text.length && !SENTENCE_END.test(text[sentenceEnd])) sentenceEnd += 1;
  if (sentenceEnd < text.length) sentenceEnd += 1;
  return { start: sentenceStart, end: sentenceEnd };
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
globalThis.ReaderVocabLocator = { MAX_SENTENCE_CHARS, sentenceWindow, sentenceAnchor, PARAGRAPH_SELECTOR, TRACKING_PARAMS, TRACKING_PREFIXES, WEB_LOCATOR_PREFIX, buildWebLocator, canonicalizeUrl, fnv1a32, normalizeWhitespace, paragraphAnchor, parseWebLocator, sanitizeTitle, siteBookId, siteHost, urlPathLabel };
