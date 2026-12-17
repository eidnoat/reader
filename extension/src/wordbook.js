/**
 * Vocabulary list shaping: search, status filter and sort.
 *
 * Kept free of DOM and storage so the rules can be unit-tested, and so the
 * browser matches the native vocabulary book, which offers the same three
 * controls: substring search over the lemma, an All/Learning/Mastered filter,
 * and a choice between collection time and alphabetical order.
 */

export const STATUS = { ALL: "all", LEARNING: "learning", MASTERED: "mastered" };
export const SORT = { RECENT: "recent", ALPHABETICAL: "az" };

/** Citation domain shown for a source: `web:en.wikipedia.org` -> `wikipedia.org`. */
export function sourceDomain(bookId) {
  return String(bookId || "").replace(/^web:/, "");
}

/**
 * Title segment of a stored locator (`web|<url>|<anchor>|<title>`).
 *
 * Falls back to the URL path when the title was never captured, matching what
 * the native core renders.
 */
export function sourceTitle(locator) {
  const parts = String(locator || "").split("|");
  if (parts[0] !== "web") return "";
  const title = (parts[3] || "").trim();
  if (title) return title;
  const url = parts[1] || "";
  const withoutScheme = url.includes("://") ? url.slice(url.indexOf("://") + 3) : url;
  const path = withoutScheme.slice(withoutScheme.indexOf("/") >>> 0);
  return path.replace(/^\/+/, "").replace(/\/+$/, "");
}

/** Applies the status filter. */
export function filterByStatus(words, status) {
  if (status === STATUS.LEARNING) return words.filter((word) => !word.mastered);
  if (status === STATUS.MASTERED) return words.filter((word) => word.mastered);
  return words;
}

/** Case-insensitive substring search over the lemma. */
export function searchWords(words, query) {
  const needle = String(query || "").trim().toLowerCase();
  if (!needle) return words;
  return words.filter((word) => word.lemma.toLowerCase().includes(needle));
}

/**
 * Sorts newest-first or A–Z.
 *
 * Alphabetical uses `localeCompare` so accented and non-ASCII lemmas order the
 * way a reader expects; ties fall back to the lemma so the order is stable.
 */
export function sortWords(words, sort) {
  const copy = [...words];
  if (sort === SORT.ALPHABETICAL) {
    copy.sort((a, b) => a.lemma.localeCompare(b.lemma, undefined, { sensitivity: "base" }));
  } else {
    copy.sort((a, b) => {
      const delta = (b.lastCreatedAt || 0) - (a.lastCreatedAt || 0);
      return delta !== 0 ? delta : a.lemma.localeCompare(b.lemma);
    });
  }
  return copy;
}

/** Search, filter and sort in the order the UI applies them. */
export function shapeWords(words, { query, status, sort } = {}) {
  return sortWords(filterByStatus(searchWords(words, query), status || STATUS.ALL), sort || SORT.RECENT);
}

/** Count per status, for the filter labels. */
export function statusCounts(words) {
  const mastered = words.filter((word) => word.mastered).length;
  return {
    all: words.length,
    learning: words.length - mastered,
    mastered,
  };
}

/**
 * Scroll speed for the citation marquee, in pixels per second.
 *
 * Constant speed rather than a fixed duration, so a slightly-too-long title does
 * not crawl while a very long one races past.
 */
export const MARQUEE_PX_PER_SECOND = 28;

/**
 * Whether a title needs to scroll, and how far.
 *
 * `contentWidth` is the text's natural width and `containerWidth` the visible
 * box. A small tolerance avoids animating for a one-pixel overflow caused by
 * sub-pixel rounding.
 */
export function marqueePlan(contentWidth, containerWidth) {
  const overflow = Math.ceil(contentWidth) - Math.floor(containerWidth);
  if (!Number.isFinite(overflow) || overflow <= 2) {
    return { scroll: false, distance: 0, duration: 0 };
  }
  // Leave a little breathing room at the end before looping back.
  const distance = overflow + 12;
  return {
    scroll: true,
    distance,
    duration: Math.max(3, Math.round((distance / MARQUEE_PX_PER_SECOND) * 10) / 10),
  };
}
