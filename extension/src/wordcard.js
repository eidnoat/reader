/**
 * Word card overlay.
 *
 * Everything lives inside a closed-ish shadow root so the host page's CSS can
 * neither reach in nor be disturbed. The card is created lazily on first use and
 * reused afterwards.
 */

const CARD_CSS = `
:host { all: initial; }
.panel {
  position: absolute;
  z-index: 2147483647;
  /* Wide enough for a long lemma plus the four header icons, but never wider
     than the viewport on a narrow window. */
  width: min(380px, calc(100vw - 24px));
  max-height: 70vh;
  overflow: auto;
  box-sizing: border-box;
  padding: 14px 16px;
  border-radius: 12px;
  background: #fff;
  color: #1a1a1a;
  --muted: #656d76;
  font: 14px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  box-shadow: 0 8px 32px rgba(0, 0, 0, .18), 0 1px 4px rgba(0, 0, 0, .12);
}
@media (prefers-color-scheme: dark) {
  .panel {
    background: #1f1f22;
    color: #ececf1;
    --muted: #8b949e;
    box-shadow: 0 8px 32px rgba(0,0,0,.6);
  }
}
/* Header: lemma + speak/collect on line one, phonetic on line two, and the
   whole-word actions pinned to the right. Matches the native card. */
.head {
  display: flex;
  align-items: flex-start;
  gap: 8px;
}
.head-main {
  display: flex;
  flex-direction: column;
  min-width: 0;
  flex: 1 1 auto;
}
.title-row {
  display: flex;
  align-items: center;
  gap: 8px;
  min-width: 0;
  flex-wrap: wrap;
}
.lemma {
  font-size: 20px;
  font-weight: 650;
  line-height: 1.25;
  /* Break an exceptionally long word instead of pushing the icons out. */
  overflow-wrap: anywhere;
  min-width: 0;
}
.title-actions {
  display: flex;
  align-items: center;
  gap: 8px;
  flex: 0 0 auto;
}
.phonetic-row {
  display: flex;
  align-items: center;
  gap: 4px;
  margin-top: 3px;
  color: var(--muted);
}
.phonetic-row .wave {
  font-size: 11px;
  opacity: .75;
}
.phonetic {
  font-size: 13px;
  min-width: 0;
  overflow-wrap: anywhere;
}
.word-actions {
  margin-left: auto;
  display: flex;
  align-items: center;
  gap: 12px;
  flex: 0 0 auto;
}
button {
  font: inherit; font-size: 13px; cursor: pointer; border-radius: 7px;
  border: 1px solid rgba(128, 128, 128, .35); background: transparent;
  color: inherit; padding: 3px 9px; line-height: 1.4;
}

/* Header icons follow the native card: no chrome at all, just the glyph, with
   a muted weight until the control is active. A bordered pill around each one
   made four boxes compete with the word itself. */
button.bare {
  border: none;
  background: none;
  padding: 2px;
  line-height: 1;
  color: var(--icon-muted, rgba(128, 128, 128, .85));
}
button.bare:hover { background: none; color: inherit; }
button.bare[data-on="true"] { color: #e0a53a; }
button.bare.mastered[data-on="true"] { color: #2f9e44; }
button.bare.danger { color: #d9534f; }
button.bare.danger:hover { color: #e05b57; }
button:hover { background: rgba(128, 128, 128, .14); }
button.icon { padding: 2px 5px; font-size: 13px; line-height: 1.5; }
button.icon[data-on="true"] { border-color: #2f9e44; color: #2f9e44; }
button.star[data-on="true"] { border-color: #e0a53a; color: #e0a53a; }
button.danger { border-color: #d9534f; color: #d9534f; }
button.small { font-size: 12px; }
button:disabled { opacity: .45; cursor: default; }
section { margin-top: 12px; }
h4 {
  margin: 0 0 6px; font-size: 11px; font-weight: 600; letter-spacing: .06em;
  text-transform: uppercase; color: var(--muted);
}
.sense { margin: 0 0 4px; }
.pos { font-style: italic; color: var(--muted); margin-right: 5px; }
.example { margin: 4px 0; }
.example .en { display: block; }
.example .zh { display: block; font-size: 13px; color: var(--muted); }
/* Sources are separated by spacing alone: a rule between every entry made a
   short list look like a table. */
.source { padding: 6px 0; }
/* Baseline alignment so the bold domain and the plain title share a line; the
   trailing icon stays vertically centred against the row. */
.citation {
  font-size: 12px; color: var(--muted); display: flex; align-items: baseline;
  gap: 6px; line-height: 1.5; min-width: 0;
}
.citation .domain { font-weight: 600; color: inherit; flex: 0 0 auto; }
.citation button {
  margin-left: auto; flex: 0 0 auto; font-size: 11px; padding: 1px 6px;
  align-self: center;
}

/* Long article titles scroll on one line rather than wrapping the citation. */
.marquee {
  flex: 1 1 auto; min-width: 0; overflow: hidden;
  white-space: nowrap; text-overflow: ellipsis;
}
/* inline-block so the scroll transform applies; vertical-align: baseline
   keeps it level with the bold domain next to it. */
.marquee > span {
  display: inline-block;
  vertical-align: baseline;
  white-space: nowrap;
  will-change: transform;
}
.marquee[data-scrolling="true"] {
  -webkit-mask-image: linear-gradient(90deg, transparent 0, #000 10px, #000 calc(100% - 10px), transparent 100%);
  mask-image: linear-gradient(90deg, transparent 0, #000 10px, #000 calc(100% - 10px), transparent 100%);
}
.marquee[data-scrolling="true"] > span {
  animation: marquee-slide var(--marquee-duration, 8s) linear infinite;
}
.marquee[data-scrolling="true"]:hover > span { animation-play-state: paused; }
@keyframes marquee-slide {
  from { transform: translateX(0); }
  to { transform: translateX(calc(-1 * var(--marquee-distance, 0px))); }
}
@media (prefers-reduced-motion: reduce) {
  .marquee[data-scrolling="true"] > span { animation: none; }
}
.sentence { margin-top: 4px; padding-left: 9px; border-left: 2px solid rgba(128,128,128,.3); }
.sentence b { font-weight: 700; }
.empty { color: var(--muted); font-size: 13px; }
.notice { margin-top: 8px; font-size: 12px; color: #b45309; }
`;

let hostElement = null;
let shadowRoot = null;
let panel = null;
let currentState = null;
let onDismiss = null;

function ensureRoot() {
  if (hostElement && hostElement.isConnected) return;
  hostElement = document.createElement("div");
  hostElement.setAttribute("data-reader-vocab-card", "");
  hostElement.style.cssText = "all: initial; position: absolute; top: 0; left: 0; z-index: 2147483647;";
  shadowRoot = hostElement.attachShadow({ mode: "open" });
  const style = document.createElement("style");
  style.textContent = CARD_CSS;
  shadowRoot.append(style);
  panel = document.createElement("div");
  panel.className = "panel";
  shadowRoot.append(panel);
  document.documentElement.append(hostElement);
}

/**
 * Inline SVG icons matching the reader's SF Symbols.
 *
 * The card lives in a page's shadow root, where SF Symbols are unavailable and
 * a text glyph like "\u266a" reads as a music note rather than a speaker. These
 * are hand-drawn at 24x24 with `currentColor`, so they inherit the muted /
 * accent / green / red states the same way the native symbols do.
 */
/* global ReaderVocabIcons */
// Same trap as before: content scripts share one isolated world, so a top-level
// `icon` here would collide with icons.js's own `function icon`.
const Icons = ReaderVocabIcons;

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function renderSources(sources, { onRemove, removable }) {
  const section = el("section");
  section.append(el("h4", null, "Sources"));
  if (!sources.length) {
    section.append(el("div", "empty", "No sources yet."));
    return section;
  }
  for (const source of sources) {
    const block = el("div", "source");
    const citation = el("div", "citation");
    citation.append(el("span", "domain", `《${source.domain}》`));
    if (source.sectionTitle) {
      const box = el("span", "marquee");
      box.title = source.sectionTitle;
      box.append(el("span", null, `· ${source.sectionTitle}`));
      citation.append(box);
    }
    if (removable) {
      // A red trash icon, as in the native source rows: the word here is long
      // enough that a "Remove" button crowded the citation.
      const remove = el("button", "bare danger small");
      remove.append(Icons.icon("trash"));
      remove.title = "Remove this source";
      remove.setAttribute("aria-label", remove.title);
      remove.addEventListener("click", () => onRemove(source.entryId));
      citation.append(remove);
    }
    block.append(citation);
    if (source.sentence) {
      const sentence = el("div", "sentence");
      appendHighlighted(sentence, source.sentence, source.lemma, source.wordForm);
      block.append(sentence);
    }
    section.append(block);
  }
  return section;
}

/** Bolds the collected word form inside the stored sentence. */
function appendHighlighted(parent, sentence, lemma, wordForm) {
  const forms = [wordForm, lemma].filter(Boolean).filter((v, i, a) => a.indexOf(v) === i);
  if (!forms.length) {
    parent.textContent = sentence;
    return;
  }
  const pattern = new RegExp(`\\b(${forms.map(escapeRegExp).join("|")})\\b`, "gi");
  let lastIndex = 0;
  let match;
  while ((match = pattern.exec(sentence)) !== null) {
    if (match.index > lastIndex) {
      parent.append(document.createTextNode(sentence.slice(lastIndex, match.index)));
    }
    parent.append(el("b", null, match[0]));
    lastIndex = match.index + match[0].length;
  }
  if (lastIndex < sentence.length) {
    parent.append(document.createTextNode(sentence.slice(lastIndex)));
  }
}

function escapeRegExp(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

/**
 * Reads a word with the browser's built-in speech synthesis.
 *
 * The native apps use an Edge TTS voice; here the local engine is good enough
 * and needs no network or key.
 */
function speakWord(text) {
  if (!text || typeof speechSynthesis === "undefined") return;
  try {
    speechSynthesis.cancel();
    const utterance = new SpeechSynthesisUtterance(text);
    utterance.lang = "en-US";
    utterance.rate = 0.95;
    speechSynthesis.speak(utterance);
  } catch {
    /* speech is a nicety; ignore failures */
  }
}

/**
 * Starts the citation marquees inside the card.
 *
 * The card lives in a shadow root, so the page-level measurements cannot see
 * these nodes; widths have to be read here after the card is in the document.
 */
function activateMarquees(root) {
  // The card can be dismissed between the render and the animation frame, which
  // nulls `panel`; reading it here threw on every close.
  if (!root || !root.isConnected) return;
  for (const box of root.querySelectorAll(".marquee")) {
    const inner = box.firstElementChild;
    if (!inner) continue;
    const overflow = Math.ceil(inner.scrollWidth) - Math.floor(box.clientWidth);
    if (!Number.isFinite(overflow) || overflow <= 2) continue;
    const distance = overflow + 12;
    box.dataset.scrolling = "true";
    box.style.setProperty("--marquee-distance", `${distance}px`);
    box.style.setProperty("--marquee-duration", `${Math.max(3, Math.round((distance / 28) * 10) / 10)}s`);
  }
}

function positionPanel(rect) {
  if (!hostElement || !panel) return;
  const margin = 8;
  // Match the responsive width above; a hardcoded value here would place the
  // clamped panel off-screen.
  const viewportWidth = window.innerWidth;
  const viewportHeight = window.innerHeight;
  const width = Math.min(380, window.innerWidth - 24);

  // Measure the rendered card without a leftover inline cap, then choose the
  // side of the selected word that actually has room. Previously the card was
  // always anchored below the word, so near the bottom of the page it ran past
  // the viewport and could grow the document.
  panel.style.maxHeight = "";
  const maxPreferredHeight = Math.max(160, Math.floor(viewportHeight * 0.7));
  const panelHeight = Math.min(
    Math.max(panel.scrollHeight || 0, panel.offsetHeight || 0),
    maxPreferredHeight,
  );
  const spaceBelow = viewportHeight - rect.bottom - margin;
  const spaceAbove = rect.top - margin;
  let height = panelHeight;
  let top;
  if (panelHeight <= spaceBelow) {
    top = rect.bottom + margin;
  } else if (panelHeight <= spaceAbove) {
    top = rect.top - margin - panelHeight;
  } else {
    const placeBelow = spaceBelow >= spaceAbove;
    const available = Math.max(0, Math.floor(placeBelow ? spaceBelow : spaceAbove));
    height = Math.min(panelHeight, Math.max(120, available));
    top = placeBelow ? rect.bottom + margin : rect.top - margin - height;
  }

  height = Math.min(height, Math.max(0, viewportHeight - margin * 2));
  top = Math.min(
    Math.max(margin, top),
    Math.max(margin, viewportHeight - margin - height),
  );
  if (height < panelHeight) {
    panel.style.maxHeight = `${Math.floor(height)}px`;
  }

  let left = rect.left;
  if (left + width > viewportWidth - margin) left = viewportWidth - width - margin;
  if (left < margin) left = margin;
  hostElement.style.left = `${window.scrollX + left}px`;
  hostElement.style.top = `${window.scrollY + top}px`;
}

/**
 * Renders the card.
 *
 * `state` is `{ lemma, phonetic?, senses?, examples?, sources, mastered,
 * canCollect, collectedHere }`.
 */
function showCard(
  state,
  {
    rect,
    onCollect,
    onRemove,
    onRemoveAll,
    onToggleMastered,
    onDismiss: dismiss,
  },
) {
  ensureRoot();
  currentState = state;
  onDismiss = dismiss;
  panel.replaceChildren();

  // Header layout mirrors the native card: the lemma sits alone on the first
  // line with speak + collect immediately to its right, and the phonetic gets
  // its own line below. Keeping all of them on one row pushed the icons out on
  // any long word.
  const head = el("div", "head");
  // Left column: lemma (+ speak/collect) on top, phonetic underneath.
  const headMain = el("div", "head-main");

  const titleRow = el("div", "title-row");
  titleRow.append(el("span", "lemma", state.lemma));

  const titleActions = el("div", "title-actions");

  const speak = el("button", "bare");
  speak.append(Icons.icon("speaker"));
  speak.title = "Read the word aloud";
  speak.setAttribute("aria-label", "Read the word aloud");
  speak.addEventListener("click", () => speakWord(state.lemma));
  titleActions.append(speak);

  if (state.canCollect) {
    const star = el("button", "bare");
    star.append(Icons.icon(state.collectedHere ? "starFilled" : "star"));
    star.dataset.on = String(Boolean(state.collectedHere));
    star.title = state.collectedHere ? "Remove this source" : "Collect this word";
    star.setAttribute("aria-label", star.title);
    star.addEventListener("click", () => onCollect());
    titleActions.append(star);
  }
  titleRow.append(titleActions);
  headMain.append(titleRow);

  if (state.phonetic) {
    const phoneticRow = el("div", "phonetic-row");
    const wave = el("span", "wave");
    // `waveform`, matching the reader: a speaker here reads as a second play
    // button next to the one in the header.
    wave.append(Icons.icon("waveform"));
    wave.setAttribute("aria-hidden", "true");
    phoneticRow.append(wave, el("span", "phonetic", `/${state.phonetic}/`));
    headMain.append(phoneticRow);
  }
  head.append(headMain);

  // Mastered and delete stay on the right of the header, as in the reader: they
  // act on the whole word, unlike the per-source star.
  if (state.sources && state.sources.length) {
    const wordActions = el("div", "word-actions");

    const mastered = el("button", "bare mastered");
    mastered.append(Icons.icon(state.mastered ? "checkCircleFilled" : "checkCircle"));
    mastered.dataset.on = String(Boolean(state.mastered));
    mastered.title = state.mastered ? "Mark as learning again" : "Mark as mastered";
    mastered.setAttribute("aria-label", mastered.title);
    mastered.addEventListener("click", () => onToggleMastered(!state.mastered));
    wordActions.append(mastered);

    const removeAll = el("button", "bare danger");
    removeAll.append(Icons.icon("trash"));
    removeAll.title = "Delete this word and all its sources";
    removeAll.setAttribute("aria-label", removeAll.title);
    removeAll.addEventListener("click", () => onRemoveAll());
    wordActions.append(removeAll);

    head.append(wordActions);
  }
  panel.append(head);

  if (state.senses && state.senses.length) {
    const section = el("section");
    section.append(el("h4", null, "Senses"));
    for (const sense of state.senses) {
      const line = el("p", "sense");
      if (sense.pos) line.append(el("span", "pos", sense.pos));
      line.append(document.createTextNode(sense.text));
      section.append(line);
    }
    panel.append(section);
  }

  if (state.examples && state.examples.length) {
    const section = el("section");
    section.append(el("h4", null, "Examples"));
    for (const example of state.examples) {
      const block = el("div", "example");
      if (example.en) block.append(el("span", "en", example.en));
      if (example.zh) block.append(el("span", "zh", example.zh));
      section.append(block);
    }
    panel.append(section);
  }

  panel.append(
    renderSources(state.sources || [], {
      onRemove,
      removable: Boolean(state.sources && state.sources.length),
    }),
  );

  if (state.notice) panel.append(el("div", "notice", state.notice));

  if (rect) positionPanel(rect);
  // Runs after layout so clientWidth reflects the final card width. Capture the
  // node instead of reading `panel` later: `hideCard()` sets it to null, and a
  // card dismissed within a frame would otherwise throw here.
  const card = panel;
  requestAnimationFrame(() => activateMarquees(card));
}

function hideCard() {
  currentState = null;
  if (hostElement) {
    hostElement.remove();
    hostElement = null;
    shadowRoot = null;
    panel = null;
  }
}

function cardElement() {
  return hostElement;
}

function isCardVisible() {
  return Boolean(hostElement && hostElement.isConnected);
}

/** Re-renders with the latest state without losing the dialog's position. */
function refreshCard(next, handlers) {
  if (!currentState) return;
  showCard(next, { ...handlers, rect: null });
}

document.addEventListener(
  "mousedown",
  (event) => {
    if (!isCardVisible()) return;
    const path = event.composedPath ? event.composedPath() : [];
    if (path.includes(hostElement)) return;
    hideCard();
    if (onDismiss) onDismiss();
  },
  true,
);

// Exposed as a global because content scripts are classic scripts.
globalThis.ReaderVocabCard = { CARD_CSS, appendHighlighted, cardElement, el, ensureRoot, escapeRegExp, hideCard, isCardVisible, positionPanel, refreshCard, renderSources, showCard };
