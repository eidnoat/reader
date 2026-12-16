/**
 * Content script: selection menu, word card wiring and in-page markers.
 *
 * The script is deliberately thin — it renders and captures context, but every
 * mutation and every read of stored vocabulary goes through the service worker
 * (see `background.js` for why networking and storage live there).
 */

/* global ReaderVocabDict, ReaderVocabLocator, ReaderVocabCard */
const { isCollectibleWord, resolveWord } = ReaderVocabDict;
const {
  buildWebLocator,
  canonicalizeUrl,
  paragraphAnchor,
  siteBookId,
  urlPathLabel,
} = ReaderVocabLocator;
const { hideCard, isCardVisible, showCard } = ReaderVocabCard;

const MENU_ATTR = "data-reader-vocab-menu";
const MARK_ATTR = "data-reader-vocab-mark";
const CONTEXT_RADIUS = 160;

let menuElement = null;
let menuSelection = null;

/** Sends a message to the service worker and unwraps the reply. */
function send(type, payload = {}) {
  return chrome.runtime.sendMessage({ type, ...payload }).then((response) => {
    if (!response) throw new Error("no response from background");
    if (!response.ok) throw new Error(response.error || "background error");
    return response.result;
  });
}

/** Plain text of the whole document, used to derive UTF-16 offsets. */
function documentText() {
  return document.body ? document.body.innerText || "" : "";
}

/**
 * Context window handed to the core so it can slice the sentence.
 *
 * The Rust side expects UTF-16 code-unit offsets into `contextText`, exactly
 * like the EPUB renderer.
 */
function contextFor(selectionText) {
  const full = documentText();
  const index = selectionText ? full.indexOf(selectionText) : -1;
  if (index < 0) {
    return { contextText: null, contextStart: null, contextEnd: null };
  }
  const start = Math.max(0, index - CONTEXT_RADIUS);
  const end = Math.min(full.length, index + selectionText.length + CONTEXT_RADIUS);
  return {
    contextText: full.slice(start, end),
    contextStart: index - start,
    contextEnd: index - start + selectionText.length,
  };
}

function currentSelectionInfo() {
  const selection = window.getSelection();
  if (!selection || selection.isCollapsed) return null;
  const text = selection.toString().trim();
  if (!isCollectibleWord(text)) return null;

  const range = selection.getRangeAt(0);
  const rect = range.getBoundingClientRect();
  if (!rect || (rect.width === 0 && rect.height === 0)) return null;

  const canonicalUrl = canonicalizeUrl(location.href);
  if (!canonicalUrl) return null;

  return {
    text,
    rect,
    range,
    canonicalUrl,
    anchor: paragraphAnchor(range.startContainer),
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
  return buildWebLocator({
    canonicalUrl: info.canonicalUrl,
    anchor: info.anchor,
    title,
  });
}

async function openCard(info) {
  const resolved = await resolveWord(info.text);
  if (!resolved) return;

  const bookId = siteBookId(info.canonicalUrl);
  const title = document.title || "";
  const locator = locatorFor(info, title);

  const render = async () => {
    const data = await send("vocab:card", { lemma: resolved.lemma });
    const here = data.entries.find((entry) => entry.locator === locator);

    const sources = data.entries.map((entry) => ({
      entryId: entry.entryId,
      lemma: entry.lemma,
      wordForm: entry.wordForm,
      domain: entry.bookId.replace(/^web:/, ""),
      sectionTitle: entry.locator.split("|")[3] || urlPathLabel(entry.locator.split("|")[1] || ""),
      sentence: entry.sentence,
    }));

    showCard(
      {
        lemma: resolved.lemma,
        senses: [],
        examples: [],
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
            const context = contextFor(info.text);
            await send("vocab:add", {
              payload: {
                lemma: resolved.lemma,
                wordForm: resolved.wordForm,
                bookId,
                locator,
                sentence: context.contextText || resolved.wordForm,
              },
            });
          }
          await refreshMarkers();
          await render();
        },
        onRemove: async (entryId) => {
          await send("vocab:remove", { entryId });
          await refreshMarkers();
          await render();
        },
        onToggleMastered: async (next) => {
          await send("vocab:mastered", { lemma: resolved.lemma, mastered: next });
          await refreshMarkers();
          await render();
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
  const wordRe = /[A-Za-z]+(?:['\u2019][A-Za-z]+)*/g;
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
function buildFormIndex(counts) {
  const index = new Map();
  for (const item of counts) {
    if (item.mastered) continue;
    const surfaces = formVariants(item.lemma);
    for (const form of surfaces) index.set(form, item);
  }
  return index;
}

function formVariants(lemma) {
  const forms = new Set([lemma]);
  const last = lemma.slice(-1);
  const stem = lemma.slice(0, -1);
  forms.add(`${lemma}s`);
  if (/(s|x|z|ch|sh)$/.test(lemma)) forms.add(`${lemma}es`);
  if (/[^aeiou]y$/.test(lemma)) {
    forms.add(`${stem}ies`);
    forms.add(`${stem}ied`);
  }
  forms.add(`${lemma}ed`);
  forms.add(`${lemma}ing`);
  forms.add(`${lemma}er`);
  forms.add(`${lemma}est`);
  if (last === "e") {
    forms.add(`${stem}ing`);
    forms.add(`${stem}ed`);
    forms.add(`${stem}er`);
    forms.add(`${stem}est`);
  }
  if (/([b-df-hj-np-tv-z])\1$/.test(lemma) === false && /[^aeiou][aeiou][b-df-hj-np-tv-z]$/.test(lemma)) {
    // run -> running, stop -> stopped
    const consonant = lemma.slice(-1);
    const base = lemma.slice(0, -1);
    forms.add(`${base}${consonant}${consonant}ing`);
    forms.add(`${base}${consonant}${consonant}ed`);
  }
  return [...forms];
}

function wrapWord(node, start, end, info) {
  const range = document.createRange();
  range.setStart(node, start);
  range.setEnd(node, end);
  const mark = document.createElement("span");
  mark.setAttribute(MARK_ATTR, "");
  mark.setAttribute("data-lemma", info.lemma);
  mark.setAttribute("data-depth", String(Math.min(3, Math.max(1, info.count))));
  mark.style.cssText =
    "position: relative; cursor: pointer; text-decoration: none; box-decoration-break: clone;";
  const bars = Math.min(3, Math.max(1, info.count));
  const shadow = [];
  for (let i = 0; i < bars; i += 1) {
    shadow.push(`0 ${2 + i * 3}px 0 -0.55px currentColor`);
  }
  mark.style.textShadow = shadow.join(", ");
  mark.title = info.lemma;
  try {
    range.surroundContents(mark);
  } catch {
    // Ranges crossing element boundaries cannot be wrapped; skip that word.
  }
  return mark;
}

async function refreshMarkers() {
  clearMarkers();
  let counts;
  try {
    counts = await send("vocab:counts");
  } catch {
    return;
  }
  if (!counts.length) return;
  const index = buildFormIndex(counts);
  if (!index.size) return;

  // Collect first, then mutate: wrapping while walking invalidates the walker.
  const hits = [];
  for (const item of walkWords(document.body)) {
    const info = index.get(item.word.toLowerCase());
    if (info) hits.push({ ...item, info });
  }
  for (const hit of hits) {
    if (!hit.node.isConnected) continue;
    wrapWord(hit.node, hit.start, hit.end, hit.info);
  }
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
  if (isCardVisible()) return;
  const target = event.target;
  if (target instanceof Element && target.closest(`[${MARK_ATTR}]`)) return;
  setTimeout(() => {
    const info = currentSelectionInfo();
    if (info) showMenu(info);
    else hideMenu();
  }, 0);
});

document.addEventListener("mousedown", (event) => {
  const target = event.target;
  if (target instanceof Element && target.closest(`[${MENU_ATTR}]`)) return;
  if (!isCardVisible()) hideMenu();
});

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    hideMenu();
    hideCard();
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
      canonicalUrl: canonicalizeUrl(location.href),
      anchor: paragraphAnchor(mark),
    });
  },
  true,
);

chrome.runtime.onMessage.addListener((message) => {
  if (message && message.type === "vocab:countsChanged") {
    // Another tab changed the vocabulary; redraw without a round trip.
    clearMarkers();
    const index = buildFormIndex(message.counts || []);
    if (index.size) {
      const hits = [];
      for (const item of walkWords(document.body)) {
        const info = index.get(item.word.toLowerCase());
        if (info) hits.push({ ...item, info });
      }
      for (const hit of hits) {
        if (!hit.node.isConnected) continue;
        wrapWord(hit.node, hit.start, hit.end, hit.info);
      }
    }
  }
  if (message && message.type === "vocab:contextMenu") {
    const info = currentSelectionInfo();
    if (info) openCard(info);
  }
  return false;
});

refreshMarkers();
