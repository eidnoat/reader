/**
 * Content script: selection menu, word card wiring and in-page markers.
 *
 * The script is deliberately thin — it renders and captures context, but every
 * mutation and every read of stored vocabulary goes through the service worker
 * (see `background.js` for why networking and storage live there).
 */

/* global ReaderVocabDict, ReaderVocabLocator, ReaderVocabCard */
//
// IMPORTANT: every content script on this page shares ONE isolated world, so a
// top-level `const`/`function` here is a redeclaration of the same name in
// dict.js / locator.js / wordcard.js. That is a SyntaxError that aborts this
// whole file, and it fails silently: no menu, no markers, no listeners.
//
// So this file declares no aliases for those modules. Everything is reached
// through its namespace object instead. Names below are only the ones this file
// genuinely owns.
const Dict = globalThis.ReaderVocabDict;
const Locator = globalThis.ReaderVocabLocator;
const WordCard = globalThis.ReaderVocabCard;

const MENU_ATTR = "data-reader-vocab-menu";
const MARK_ATTR = "data-reader-vocab-mark";
const CONTEXT_RADIUS = 160;

let menuElement = null;
let menuSelection = null;

/**
 * Sends a message to the service worker and unwraps the reply.
 *
 * Goes through the retrying helper so a worker that is still booting gets a
 * instead of surfacing as a failed lookup.
 */
async function send(type, payload = {}) {
  const response = await Dict.askWorkerViaNamespace({ type, ...payload });
  if (!response) throw new Error("no response from background");
  if (!response.ok) throw new Error(response.error || "background error");
  return response.result;
}

const PARAGRAPH_QUERY = "p, li, blockquote, h1, h2, h3, h4, h5, h6, td, dd";

/** Nearest block-level ancestor that holds a whole sentence or paragraph. */
function paragraphOf(node) {
  const element = node && node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
  if (!element || !element.closest) return null;
  return element.closest(PARAGRAPH_QUERY) || element;
}

/** A degenerate Range covering an element's text, for marker clicks. */
function rangeOfElement(element) {
  const range = document.createRange();
  range.selectNodeContents(element);
  return range;
}

/**
 * True when a selection crosses block boundaries.
 *
 * Words split by inline markup (`<b>run</b>ning`) stay inside one paragraph and
 * are fine, but a selection running from one paragraph into the next would yield
 * a bogus "word", so it must not offer the menu.
 */
function spansMultipleBlocks(range) {
  const startBlock = paragraphOf(range.startContainer);
  const endBlock = paragraphOf(range.endContainer);
  if (!startBlock || !endBlock) return false;
  return startBlock !== endBlock;
}

/** Character offset of `node`'s start relative to an ancestor element. */
function offsetWithin(ancestor, node, offset) {
  const range = document.createRange();
  range.setStart(ancestor, 0);
  range.setEnd(node, offset);
  return range.toString().length;
}

/**
 * Sentence around the selection, plus a context window for the core.
 *
 * Searching the whole document for the selected text would pick the first
 * occurrence, which is often a heading or a previous paragraph. The offsets are
 * therefore measured inside the paragraph that actually contains the selection,
 * then widened to the enclosing sentence by `Locator.sentenceWindow`.
 *
 * Offsets are UTF-16 code units, matching `sentence_at_utf16` on the Rust side.
 */
function contextFor(range) {
  const paragraph = paragraphOf(range.startContainer);
  if (!paragraph) return { contextText: null, contextStart: null, contextEnd: null };

  const text = paragraph.textContent || "";
  const start = offsetWithin(paragraph, range.startContainer, range.startOffset);
  const end = offsetWithin(paragraph, range.endContainer, range.endOffset);
  return Locator.sentenceWindow(text, start, end, CONTEXT_RADIUS);
}

/**
 * Reports a failed lookup instead of failing silently.
 *
 * A missing menu is indistinguishable from a broken extension, so a worker
 * problem is surfaced once per page rather than swallowed. Genuine "not a word"
 * answers never reach here.
 */
let lookupErrorReported = false;
function reportLookupError(error) {
  if (lookupErrorReported) return;
  lookupErrorReported = true;
  const detail = String((error && error.message) || error);
  // "Extension context invalidated" means the extension was reloaded while this
  // page was open: no message can ever succeed until the page is refreshed, so
  // say that instead of sending the reader to the service worker logs.
  if (/context invalidated/i.test(detail)) {
    console.warn(
      "[Reader Vocabulary] The extension was reloaded; refresh this page to collect words again.",
    );
    return;
  }
  console.error(
    "[Reader Vocabulary] Could not reach the dictionary worker; selections will not offer a word. " +
      `Check chrome://extensions for service worker errors. (${detail})`,
  );
}

/**
 * Snapshot of the current selection, or `null` when it would not produce a card.
 *
 * Async because the dictionary lookup runs in the service worker.
 */
async function currentSelectionInfo() {
  const selection = window.getSelection();
  if (!selection || selection.isCollapsed) return null;
  const text = selection.toString().trim();
  try {
    if (!(await Dict.isCollectibleWord(text))) return null;
  } catch (error) {
    reportLookupError(error);
    return null;
  }

  const range = selection.getRangeAt(0);
  if (spansMultipleBlocks(range)) return null;
  const rect = range.getBoundingClientRect();
  if (!rect || (rect.width === 0 && rect.height === 0)) return null;

  const canonicalUrl = Locator.canonicalizeUrl(location.href);
  if (!canonicalUrl) return null;

  return {
    text,
    rect,
    range,
    canonicalUrl,
    anchor: Locator.paragraphAnchor(range.startContainer),
  };
}

function hideMenu() {
  if (menuElement) {
    menuElement.remove();
    menuElement = null;
  }
  menuSelection = null;
}

function showMenu(info) {
  hideMenu();
  const menu = document.createElement("div");
  menu.setAttribute(MENU_ATTR, "");
  menu.textContent = "Word";
  Object.assign(menu.style, {
    all: "initial",
    position: "absolute",
    zIndex: "2147483647",
    padding: "5px 11px",
    borderRadius: "8px",
    background: "#1f2937",
    color: "#fff",
    font: "13px/1.3 -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif",
    cursor: "pointer",
    boxShadow: "0 3px 12px rgba(0,0,0,.35)",
    userSelect: "none",
  });
  menu.style.left = `${window.scrollX + info.rect.left}px`;
  menu.style.top = `${window.scrollY + info.rect.bottom + 6}px`;
  menu.addEventListener("mousedown", (event) => {
    // Keep the browser's selection alive while the click resolves.
    event.preventDefault();
    event.stopPropagation();
  });
  menu.addEventListener("click", (event) => {
    event.preventDefault();
    event.stopPropagation();
    const target = menuSelection;
    hideMenu();
    if (target) openCard(target);
  });
  document.documentElement.append(menu);
  menuElement = menu;
  menuSelection = info;
}

/** Builds the locator for a selection, reusing a stable title. */
function locatorFor(info, title) {
  return Locator.buildWebLocator({
    canonicalUrl: info.canonicalUrl,
    anchor: info.anchor,
    title,
  });
}

/**
 * Title to embed for this location, reusing the one captured the first time.
 *
 * The title is part of the locator and the locator is part of the core's
 * uniqueness key, so re-reading `document.title` on every visit would create a
 * duplicate source after a page rename.
 */
async function stableTitleFor(info) {
  const identity = `${info.canonicalUrl}#${info.anchor}`;
  try {
    const result = await send("vocab:title", { identity, title: document.title || "" });
    return result.title;
  } catch {
    // Storage unavailable: fall back to the live title rather than blocking.
    return document.title || "";
  }
}

/**
 * Flattens the dictionary record into what the card renders.
 *
 * The Rust side groups senses by part of speech and localises the `other`
 * bucket; the same fallback labels are used here.
 */
function senseRows(entry) {
  if (!entry || !entry.senses) return [];
  const rows = [];
  for (const sense of entry.senses) {
    const pos = sense.pos && sense.pos !== "other" ? sense.pos : "";
    for (const meaning of sense.meanings || []) {
      if (meaning) rows.push({ pos, text: meaning });
    }
  }
  return rows;
}

function exampleRows(entry) {
  if (!entry || !entry.examples) return [];
  return entry.examples
    .filter((item) => item && item.en)
    .map((item) => ({ en: item.en, zh: item.zh || "" }));
}

async function openCard(info) {
  // The dictionary is local, so resolution is synchronous; keeping the await
  // shape lets P4 swap in a worker-backed lookup without touching callers.
  const resolved = await Dict.resolveWord(info.text);
  if (!resolved) return;

  const bookId = Locator.siteBookId(info.canonicalUrl);
  const title = await stableTitleFor(info);
  const locator = locatorFor(info, title);

  const render = async () => {
    const data = await send("vocab:card", { lemma: resolved.lemma });
    const here = data.entries.find((entry) => entry.locator === locator);

    const sources = data.entries.map((entry) => ({
      entryId: entry.entryId,
      lemma: entry.lemma,
      wordForm: entry.wordForm,
      domain: entry.bookId.replace(/^web:/, ""),
      sectionTitle: entry.locator.split("|")[3] || Locator.urlPathLabel(entry.locator.split("|")[1] || ""),
      sentence: entry.sentence,
    }));

    WordCard.showCard(
      {
        lemma: resolved.lemma,
        phonetic: resolved.entry ? resolved.entry.phonetic : null,
        senses: senseRows(resolved.entry),
        examples: exampleRows(resolved.entry),
        sources,
        mastered: data.mastered,
        canCollect: true,
        collectedHere: Boolean(here),
      },
      {
        rect: info.rect,
        onCollect: async () => {
          if (here) {
            await send("vocab:remove", { entryId: here.entryId });
          } else {
            const context = contextFor(info.range);
            await send("vocab:add", {
              payload: {
                lemma: resolved.lemma,
                wordForm: resolved.wordForm,
                bookId,
                locator,
                // Single sentence, matching what the native apps store.
                sentence: context.sentence || resolved.wordForm,
              },
            });
          }
          await refreshMarkers().catch((error) => reportLookupError(error));

/**
 * Console diagnostics: `ReaderVocabDebug.markers()`.
 *
 * Wrapping failures are invisible by nature (the text simply stays plain), so
 * there has to be a way to ask the page what it actually computed.
 */
globalThis.ReaderVocabDebug = {
  async markers() {
    const counts = await send("vocab:counts");
    const index = buildFormIndex(Array.isArray(counts) ? counts : []);
    const candidates = [];
    for (const item of walkWords(document.body)) {
      const info = index.get(item.word.toLowerCase());
      if (info) candidates.push({ word: item.word, lemma: info.lemma });
    }
    return {
      collectedLemmas: (counts || []).map((c) => c.lemma),
      indexSize: index.size,
      formSamples: [...index.keys()].slice(0, 20),
      matchedOnPage: candidates,
      existingMarks: document.querySelectorAll(`[${MARK_ATTR}]`).length,
    };
  },
  async recollect() {
    await refreshMarkers();
    return document.querySelectorAll(`[${MARK_ATTR}]`).length;
  },
};
          await render();
        },
        onRemove: async (entryId) => {
          await send("vocab:remove", { entryId });
          await refreshMarkers().catch((error) => reportLookupError(error));

/**
 * Console diagnostics: `ReaderVocabDebug.markers()`.
 *
 * Wrapping failures are invisible by nature (the text simply stays plain), so
 * there has to be a way to ask the page what it actually computed.
 */
globalThis.ReaderVocabDebug = {
  async markers() {
    const counts = await send("vocab:counts");
    const index = buildFormIndex(Array.isArray(counts) ? counts : []);
    const candidates = [];
    for (const item of walkWords(document.body)) {
      const info = index.get(item.word.toLowerCase());
      if (info) candidates.push({ word: item.word, lemma: info.lemma });
    }
    return {
      collectedLemmas: (counts || []).map((c) => c.lemma),
      indexSize: index.size,
      formSamples: [...index.keys()].slice(0, 20),
      matchedOnPage: candidates,
      existingMarks: document.querySelectorAll(`[${MARK_ATTR}]`).length,
    };
  },
  async recollect() {
    await refreshMarkers();
    return document.querySelectorAll(`[${MARK_ATTR}]`).length;
  },
};
          await render();
        },
        onRemoveAll: async () => {
          // Delete the word outright: every source goes, and the card closes.
          const latest = await send("vocab:card", { lemma: resolved.lemma });
          for (const entry of latest.entries) {
            await send("vocab:remove", { entryId: entry.entryId });
          }
          await refreshMarkers().catch((error) => reportLookupError(error));

/**
 * Console diagnostics: `ReaderVocabDebug.markers()`.
 *
 * Wrapping failures are invisible by nature (the text simply stays plain), so
 * there has to be a way to ask the page what it actually computed.
 */
globalThis.ReaderVocabDebug = {
  async markers() {
    const counts = await send("vocab:counts");
    const index = buildFormIndex(Array.isArray(counts) ? counts : []);
    const candidates = [];
    for (const item of walkWords(document.body)) {
      const info = index.get(item.word.toLowerCase());
      if (info) candidates.push({ word: item.word, lemma: info.lemma });
    }
    return {
      collectedLemmas: (counts || []).map((c) => c.lemma),
      indexSize: index.size,
      formSamples: [...index.keys()].slice(0, 20),
      matchedOnPage: candidates,
      existingMarks: document.querySelectorAll(`[${MARK_ATTR}]`).length,
    };
  },
  async recollect() {
    await refreshMarkers();
    return document.querySelectorAll(`[${MARK_ATTR}]`).length;
  },
};
          WordCard.hideCard();
        },
        onToggleMastered: async (next) => {
          await send("vocab:mastered", { lemma: resolved.lemma, mastered: next });
          await refreshMarkers().catch((error) => reportLookupError(error));

/**
 * Console diagnostics: `ReaderVocabDebug.markers()`.
 *
 * Wrapping failures are invisible by nature (the text simply stays plain), so
 * there has to be a way to ask the page what it actually computed.
 */
globalThis.ReaderVocabDebug = {
  async markers() {
    const counts = await send("vocab:counts");
    const index = buildFormIndex(Array.isArray(counts) ? counts : []);
    const candidates = [];
    for (const item of walkWords(document.body)) {
      const info = index.get(item.word.toLowerCase());
      if (info) candidates.push({ word: item.word, lemma: info.lemma });
    }
    return {
      collectedLemmas: (counts || []).map((c) => c.lemma),
      indexSize: index.size,
      formSamples: [...index.keys()].slice(0, 20),
      matchedOnPage: candidates,
      existingMarks: document.querySelectorAll(`[${MARK_ATTR}]`).length,
    };
  },
  async recollect() {
    await refreshMarkers();
    return document.querySelectorAll(`[${MARK_ATTR}]`).length;
  },
};
          await render();
        },
        onOpenWordbook: (lemma) => {
          send("vocab:openWordbook", { lemma }).catch(reportLookupError);
        },
        onDismiss: () => {},
      },
    );
  };

  await render();
}

// ---- markers ---------------------------------------------------------------

/** Splits a text node into words with their character offsets. */
function* walkWords(root) {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
    acceptNode(node) {
      if (!node.nodeValue || !node.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
      const parent = node.parentElement;
      if (!parent) return NodeFilter.FILTER_REJECT;
      const tag = parent.tagName;
      if (tag === "SCRIPT" || tag === "STYLE" || tag === "NOSCRIPT" || tag === "TEXTAREA") {
        return NodeFilter.FILTER_REJECT;
      }
      if (parent.closest(`[${MARK_ATTR}]`)) return NodeFilter.FILTER_REJECT;
      return NodeFilter.FILTER_ACCEPT;
    },
  });
  // Same shape as `bridge.js`'s VOCAB_TOKEN_RE so hyphenated words match.
  const wordRe = /[A-Za-z]+(?:['\u2019\-][A-Za-z]+)*/g;
  let node;
  while ((node = walker.nextNode())) {
    const text = node.nodeValue;
    let match;
    wordRe.lastIndex = 0;
    while ((match = wordRe.exec(text)) !== null) {
      yield { node, start: match.index, end: match.index + match[0].length, word: match[0] };
    }
  }
}

/** Maps every surface form to its lemma using the same suffix rules as dict.js. */
/**
 * Surface form -> collected word, for the marker pass.
 *
 * The form list comes from the worker, which reads it from the dictionary's
 * reverse index. A local rule table used to live here, but it could only derive
 * regular suffixes, so `ran` (from `run`) and `went` (from `go`) stayed
 * unmarked. `forms` falls back to the lemma for older stored rows.
 */
function buildFormIndex(counts) {
  const index = new Map();
  for (const item of counts) {
    if (item.mastered) continue;
    const forms = Array.isArray(item.forms) && item.forms.length ? item.forms : [item.lemma];
    for (const form of forms) {
      const key = form.toLowerCase();
      // One entry per lemma, so a form can only appear once; `has` just guards
      // against the unlikely case of two lemmas sharing a surface form.
      if (!index.has(key)) index.set(key, item);
    }
  }
  return index;
}

function wrapWord(node, start, end, info, expected) {
  // The offsets are node-relative, but `clearMarkers()` calls `normalize()`,
  // which merges adjacent text nodes and can leave a cached node shorter than
  // the text it was measured against. Without this guard `setStart` throws
  // ("Offset is larger than the node's length") and aborts the whole pass.
  const text = node && node.nodeValue;
  if (typeof text !== "string" || start < 0 || end > text.length || end <= start) {
    return false;
  }
  // Only mark the exact word, even if the node shifted under us.
  const slice = text.slice(start, end);
  if (!slice.trim()) return false;

  const range = document.createRange();
  try {
    range.setStart(node, start);
    range.setEnd(node, end);
  } catch {
    return false;
  }
  // The page can mutate the DOM during the `await` in refreshMarkers, so
  // confirm the range still covers the word that was matched while walking.
  if (expected && range.toString().toLowerCase() !== expected.toLowerCase()) {
    return false;
  }
  const mark = document.createElement("span");
  mark.setAttribute(MARK_ATTR, "");
  mark.setAttribute("data-lemma", info.lemma);
  mark.setAttribute("data-depth", String(Math.min(3, Math.max(1, info.count))));
  mark.style.cssText =
    "position: relative; cursor: pointer; text-decoration: none; box-decoration-break: clone;";
  // Bars sit just inside the line box rather than a fixed pixel step: at
  // 3 bars a hard 3px pitch reaches ~8px, which collides with the next line on
  // tight `line-height` pages. Scaling with the computed font size keeps the
  // group inside the descender area.
  const bars = Math.min(3, Math.max(1, info.count));
  const fontSize = parseFloat(getComputedStyle(node.parentElement || document.body).fontSize) || 16;
  const pitch = Math.max(1.5, Math.min(2.5, fontSize * 0.12));
  const base = Math.max(1, fontSize * 0.06);
  const shadow = [];
  for (let i = 0; i < bars; i += 1) {
    shadow.push(`0 ${(base + i * pitch).toFixed(2)}px 0 -0.6px currentColor`);
  }
  mark.style.textShadow = shadow.join(", ");
  mark.title = info.lemma;
  try {
    range.surroundContents(mark);
    return true;
  } catch {
    // `surroundContents` refuses a range that partially selects a non-text
    // node, which happens when the word spans multiple inline elements.
    return false;
  }
}

async function refreshMarkers() {
  clearMarkers();
  let counts;
  try {
    counts = await send("vocab:counts");
  } catch {
    return;
  }
  // `send` resolves to whatever the worker returned; a handler without a value
  // yields null, and `null.length` used to throw as an unhandled rejection.
  if (!Array.isArray(counts) || !counts.length) return;
  const index = buildFormIndex(counts);
  if (!index.size) return;

  // Collect first, then mutate: wrapping while walking invalidates the walker.
  const hits = [];
  for (const item of walkWords(document.body)) {
    const info = index.get(item.word.toLowerCase());
    if (info) hits.push({ ...item, info });
  }

  let wrapped = 0;
  for (const hit of hits) {
    if (!hit.node.isConnected) continue;
    if (wrapWord(hit.node, hit.start, hit.end, hit.info, hit.word)) wrapped += 1;
  }

  if (hits.length && !wrapped) {
    // Every candidate failed to wrap. Silence here looked like "markers do not
    // work" with no way to find out why, so report it once per page.
    reportMarkerFailure(hits.length);
  }
}

let markerFailureReported = false;
function reportMarkerFailure(count) {
  if (markerFailureReported) return;
  markerFailureReported = true;
  console.warn(
    `[Reader Vocabulary] ${count} collected word(s) matched page text but could not be marked; ` +
      "their text sits across element boundaries that cannot be split.",
  );
}

function clearMarkers() {
  for (const mark of document.querySelectorAll(`[${MARK_ATTR}]`)) {
    const parent = mark.parentNode;
    if (!parent) continue;
    while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
    parent.removeChild(mark);
    parent.normalize();
  }
}

// ---- events ----------------------------------------------------------------

document.addEventListener("mouseup", (event) => {
  if (event.button !== 0) return;
  if (WordCard.isCardVisible()) return;
  const target = event.target;
  if (target instanceof Element && target.closest(`[${MARK_ATTR}]`)) return;
  // Deferred so the browser finishes updating the selection first; the lookup
  // itself crosses to the service worker, hence the async callback.
  setTimeout(async () => {
    const info = await currentSelectionInfo();
    if (info) showMenu(info);
    else hideMenu();
  }, 0);
});

document.addEventListener("mousedown", (event) => {
  const target = event.target;
  if (target instanceof Element && target.closest(`[${MENU_ATTR}]`)) return;
  if (!WordCard.isCardVisible()) hideMenu();
});

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    hideMenu();
    WordCard.hideCard();
  }
});

document.addEventListener("scroll", hideMenu, true);

document.addEventListener(
  "click",
  (event) => {
    const target = event.target;
    if (!(target instanceof Element)) return;
    const mark = target.closest(`[${MARK_ATTR}]`);
    if (!mark) return;
    event.preventDefault();
    event.stopPropagation();
    const rect = mark.getBoundingClientRect();
    openCard({
      text: mark.textContent || "",
      rect,
      range: rangeOfElement(mark),
      canonicalUrl: Locator.canonicalizeUrl(location.href),
      anchor: Locator.paragraphAnchor(mark),
    });
  },
  true,
);

chrome.runtime.onMessage.addListener((message) => {
  if (message && message.type === "vocab:countsChanged") {
    // Another tab changed the vocabulary; redraw without a round trip.
    clearMarkers();
    const incoming = Array.isArray(message.counts) ? message.counts : [];
    const index = buildFormIndex(incoming);
    if (index.size) {
      const hits = [];
      for (const item of walkWords(document.body)) {
        const info = index.get(item.word.toLowerCase());
        if (info) hits.push({ ...item, info });
      }
      for (const hit of hits) {
        if (!hit.node.isConnected) continue;
        wrapWord(hit.node, hit.start, hit.end, hit.info, hit.word);
      }
    }
  }
  if (message && message.type === "vocab:contextMenu") {
    currentSelectionInfo().then((info) => {
      if (info) openCard(info);
    });
  }
  return false;
});

refreshMarkers().catch((error) => reportLookupError(error));

/**
 * Console diagnostics: `ReaderVocabDebug.markers()`.
 *
 * Wrapping failures are invisible by nature (the text simply stays plain), so
 * there has to be a way to ask the page what it actually computed.
 */
globalThis.ReaderVocabDebug = {
  async markers() {
    const counts = await send("vocab:counts");
    const index = buildFormIndex(Array.isArray(counts) ? counts : []);
    const candidates = [];
    for (const item of walkWords(document.body)) {
      const info = index.get(item.word.toLowerCase());
      if (info) candidates.push({ word: item.word, lemma: info.lemma });
    }
    return {
      collectedLemmas: (counts || []).map((c) => c.lemma),
      indexSize: index.size,
      formSamples: [...index.keys()].slice(0, 20),
      matchedOnPage: candidates,
      existingMarks: document.querySelectorAll(`[${MARK_ATTR}]`).length,
    };
  },
  async recollect() {
    await refreshMarkers();
    return document.querySelectorAll(`[${MARK_ATTR}]`).length;
  },
};
