/**
 * Vocabulary book page: list on the left, detail on the right.
 *
 * Mirrors the native vocabulary screen: substring search, an
 * All/Learning/Mastered filter, and Recent / A–Z sorting. The data comes from
 * the service worker; this module only shapes and renders it.
 */

import { icon } from "./icons.page.js";
import {
  SORT,
  STATUS,
  marqueePlan,
  searchWords,
  shapeWords,
  sortWords,
  sourceDomain,
  sourceTitle,
  statusCounts,
} from "./wordbook.js";

const el = (id) => document.getElementById(id);

const listEl = el("wordList");
// Rendered into the width-constrained column inside the scrolling pane, so the
// content and its header actions stay close to each other on a wide window.
const detailEl = el("detailBody");
const totalEl = el("total");
const searchEl = el("search");

/** UI state; the sort preference persists like it does on device. */
const state = {
  words: [],
  query: "",
  status: STATUS.ALL,
  sort: SORT.RECENT,
  selected: null,
};

function send(type, payload = {}) {
  return chrome.runtime.sendMessage({ type, ...payload }).then((response) => {
    if (!response) throw new Error("no response from background");
    if (!response.ok) throw new Error(response.error || "background error");
    return response.result;
  });
}

// ---- rendering -------------------------------------------------------------

function renderTotal() {
  const counts = statusCounts(state.words);
  totalEl.textContent = counts.all ? `${counts.all} words` : "";
}

function renderList() {
  const visible = shapeWords(state.words, state);
  const previous = listEl.scrollTop;
  listEl.replaceChildren();

  if (!visible.length) {
    const empty = document.createElement("li");
    empty.className = "empty";
    empty.textContent = state.words.length ? "No matches." : "No words yet.";
    listEl.append(empty);
    return;
  }

  for (const word of visible) {
    const item = document.createElement("li");
    item.setAttribute("role", "option");
    item.setAttribute("aria-selected", String(word.lemma === state.selected));

    const lemma = document.createElement("span");
    lemma.className = "lemma";
    lemma.textContent = word.lemma;
    item.append(lemma);

    if (word.mastered) {
      // Same green filled check as the detail header's mastered action, so the
      // list marker and the button read as one state rather than two styles.
      const mark = document.createElement("span");
      mark.className = "mastered-mark";
      mark.title = "Mastered";
      mark.setAttribute("role", "img");
      mark.setAttribute("aria-label", "Mastered");
      mark.append(icon("checkCircleFilled"));
      item.append(mark);
    }

    const count = document.createElement("span");
    count.className = "count";
    count.textContent = String(word.count);
    item.append(count);

    item.addEventListener("click", () => select(word.lemma));
    listEl.append(item);
  }
  listEl.scrollTop = previous;
}

/** Bolds the collected form inside a stored sentence. */
/**
 * One-line title that scrolls when it overflows instead of wrapping.
 *
 * Measured after insertion because the width depends on the final layout; a
 * ResizeObserver re-checks it so opening the sidebar or resizing the window does
 * not leave a stale scroll offset.
 */
function marqueeTitle(text) {
  const box = document.createElement("div");
  box.className = "marquee";
  box.title = text;
  const inner = document.createElement("span");
  inner.textContent = text;
  box.append(inner);

  const measure = () => {
    const plan = marqueePlan(inner.scrollWidth, box.clientWidth);
    if (!plan.scroll) {
      box.removeAttribute("data-scrolling");
      box.style.removeProperty("--marquee-distance");
      box.style.removeProperty("--marquee-duration");
      return;
    }
    box.dataset.scrolling = "true";
    box.style.setProperty("--marquee-distance", `${plan.distance}px`);
    box.style.setProperty("--marquee-duration", `${plan.duration}s`);
  };

  // Layout is not ready until the node is in the document, so defer one frame.
  requestAnimationFrame(measure);
  if (typeof ResizeObserver !== "undefined") {
    const observer = new ResizeObserver(measure);
    observer.observe(box);
  }
  return box;
}

function sentenceNode(sentence, lemma, wordForm) {
  const node = document.createElement("div");
  node.className = "sentence";
  const forms = [wordForm, lemma].filter(Boolean).filter((v, i, a) => a.indexOf(v) === i);
  if (!forms.length) {
    node.textContent = sentence;
    return node;
  }
  const escaped = forms.map((f) => f.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
  const pattern = new RegExp(`\\b(${escaped.join("|")})\\b`, "gi");
  let last = 0;
  let match;
  while ((match = pattern.exec(sentence)) !== null) {
    if (match.index > last) node.append(document.createTextNode(sentence.slice(last, match.index)));
    const bold = document.createElement("b");
    bold.textContent = match[0];
    node.append(bold);
    last = match.index + match[0].length;
  }
  if (last < sentence.length) node.append(document.createTextNode(sentence.slice(last)));
  return node;
}

function section(title, children) {
  const wrapper = document.createDocumentFragment();
  const heading = document.createElement("h2");
  heading.textContent = title;
  wrapper.append(heading, ...children);
  return wrapper;
}

function actionButton(content, { title, danger, bare, mastered, onClick }) {
  const button = document.createElement("button");
  // Either a string or a prepared icon node.
  if (typeof content === "string") button.textContent = content;
  else button.append(content);
  if (title) {
    button.title = title;
    button.setAttribute("aria-label", title);
  }
  if (danger) button.classList.add("danger");
  if (bare) button.classList.add("bare");
  if (mastered) button.dataset.on = "true";
  button.addEventListener("click", onClick);
  return button;
}

function renderDetail() {
  const word = state.words.find((item) => item.lemma === state.selected);
  detailEl.replaceChildren();
  if (!word) {
    const placeholder = document.createElement("div");
    placeholder.className = "placeholder";
    placeholder.innerHTML =
      "<strong>No word selected</strong>Pick a word on the left, or collect one by selecting text on any page.";
    detailEl.append(placeholder);
    return;
  }

  // Same header shape as the word card: lemma with speak/collect beside it, the
  // phonetic on its own line under a waveform glyph, and the whole-word actions
  // on the right. The page previously put the phonetic inline and dropped the
  // star entirely, so the two views of one word looked unrelated.
  const head = document.createElement("div");
  head.className = "detail-head";

  const headMain = document.createElement("div");
  headMain.className = "head-main";

  const titleRow = document.createElement("div");
  titleRow.className = "title-row";
  const lemma = document.createElement("span");
  lemma.className = "lemma-lg";
  lemma.textContent = word.lemma;
  titleRow.append(lemma);

  // Speak sits beside the word, as in the reader -- not in the corner with the
  // whole-word actions. The page has no "collect this occurrence" action (every
  // source is already in the book), so the star here is a passive marker.
  const titleActions = document.createElement("div");
  titleActions.className = "title-actions";
  titleActions.append(
    actionButton(icon("speaker"), {
      title: "Read the word aloud",
      onClick: () => speak(word.lemma),
      bare: true,
    }),
  );
  const marker = icon("starFilled");
  marker.setAttribute("aria-hidden", "true");
  marker.classList.add("collected-mark");
  titleActions.append(marker);
  titleRow.append(titleActions);
  headMain.append(titleRow);

  if (word.entry && word.entry.phonetic) {
    const phoneticRow = document.createElement("div");
    phoneticRow.className = "phonetic-row";
    const wave = document.createElement("span");
    wave.className = "wave";
    wave.setAttribute("aria-hidden", "true");
    wave.append(icon("waveform"));
    const phonetic = document.createElement("span");
    phonetic.className = "phonetic";
    phonetic.textContent = `/${word.entry.phonetic}/`;
    phoneticRow.append(wave, phonetic);
    headMain.append(phoneticRow);
  }
  head.append(headMain);

  const actions = document.createElement("div");
  actions.className = "detail-actions";
  actions.append(
    actionButton(icon(word.mastered ? "checkCircleFilled" : "checkCircle"), {
      title: word.mastered ? "Mark as learning again" : "Mark as mastered",
      onClick: () => toggleMastered(word.lemma, !word.mastered),
      bare: true,
      mastered: word.mastered,
    }),
    actionButton(icon("trash"), {
      title: "Delete this word and all its sources",
      danger: true,
      bare: true,
      onClick: () => removeWord(word),
    }),
  );
  head.append(actions);
  detailEl.append(head);

  if (word.entry && word.entry.senses && word.entry.senses.length) {
    const senses = [];
    for (const sense of word.entry.senses) {
      const pos = sense.pos && sense.pos !== "other" ? sense.pos : "";
      for (const meaning of sense.meanings || []) {
        if (!meaning) continue;
        const line = document.createElement("p");
        line.className = "sense";
        if (pos) {
          const tag = document.createElement("span");
          tag.className = "pos";
          tag.textContent = pos;
          line.append(tag);
        }
        line.append(document.createTextNode(meaning));
        senses.push(line);
      }
    }
    if (senses.length) detailEl.append(section("Senses", senses));
  }

  if (word.entry && word.entry.examples && word.entry.examples.length) {
    const examples = [];
    for (const item of word.entry.examples) {
      if (!item || !item.en) continue;
      const block = document.createElement("div");
      block.className = "example";
      const en = document.createElement("span");
      en.className = "en";
      en.textContent = item.en;
      block.append(en);
      if (item.zh) {
        const zh = document.createElement("span");
        zh.className = "zh";
        zh.textContent = item.zh;
        block.append(zh);
      }
      examples.push(block);
    }
    if (examples.length) detailEl.append(section("Examples", examples));
  }

  const sources = [];
  if (!word.sources.length) {
    const empty = document.createElement("div");
    empty.className = "empty";
    empty.textContent = "No sources.";
    sources.push(empty);
  }
  for (const source of word.sources) {
    const block = document.createElement("div");
    block.className = "source";

    const citation = document.createElement("div");
    citation.className = "citation";
    const domain = document.createElement("span");
    domain.className = "domain";
    // Books show their title (from the remote index); site books their host.
    domain.textContent = `《${source.bookTitle || sourceDomain(source.bookId)}》`;
    citation.append(domain);

    const title = sourceTitle(source.locator);
    if (title) citation.append(marqueeTitle(`· ${title}`));

    citation.append(
      // Icon-only, matching the card and the native source rows.
      actionButton(icon("trash"), {
        title: "Remove this source only",
        danger: true,
        bare: true,
        onClick: () => removeSource(source.entryId),
      }),
    );

    block.append(citation, sentenceNode(source.sentence, word.lemma, source.wordForm));
    sources.push(block);
  }
  detailEl.append(section("Sources", sources));
}

function renderAll() {
  renderTotal();
  renderList();
  renderDetail();
}

// ---- actions ---------------------------------------------------------------

function speak(text) {
  if (!text || typeof speechSynthesis === "undefined") return;
  try {
    speechSynthesis.cancel();
    const utterance = new SpeechSynthesisUtterance(text);
    utterance.lang = "en-US";
    utterance.rate = 0.95;
    speechSynthesis.speak(utterance);
  } catch {
    /* speech is a nicety */
  }
}

async function select(lemma) {
  state.selected = lemma;
  renderAll();
  // Deep-link the selection so a reload keeps the reader's place.
  const url = new URL(location.href);
  url.searchParams.set("word", lemma);
  history.replaceState(null, "", url);
}

async function reload({ keepSelection = true } = {}) {
  state.words = await send("vocab:wordbook");
  if (!keepSelection || !state.words.some((w) => w.lemma === state.selected)) {
    state.selected = null;
  }
  renderAll();
  updateUrl();
}

async function toggleMastered(lemma, mastered) {
  await send("vocab:mastered", { lemma, mastered });
  await reload();
}

async function removeSource(entryId) {
  await send("vocab:remove", { entryId });
  await reload();
}

async function removeWord(word) {
  // No modal: the button is already behind a confirmation label and every
  // source is individually removable in the list above.
  if (!window.confirm(`Delete "${word.lemma}" and all ${word.count} source(s)?`)) return;
  for (const source of word.sources) {
    await send("vocab:remove", { entryId: source.entryId });
  }
  state.selected = null;
  await reload();
}

function updateUrl() {
  const url = new URL(location.href);
  if (state.selected) url.searchParams.set("word", state.selected);
  else url.searchParams.delete("word");
  history.replaceState(null, "", url);
}

// ---- controls --------------------------------------------------------------

searchEl.addEventListener("input", () => {
  state.query = searchEl.value;
  renderList();
});

el("statusFilter").addEventListener("click", (event) => {
  const button = event.target.closest("button[data-status]");
  if (!button) return;
  state.status = button.dataset.status;
  for (const other of el("statusFilter").querySelectorAll("button")) {
    other.setAttribute("aria-pressed", String(other === button));
  }
  renderList();
});

/**
 * Reflects the active sort in the menu's check marks and the button's tooltip.
 *
 * The menu labels are only "Time" / "A–Z" now, so the tooltip is the one place
 * that still spells out what the control does -- as in the native builds, where
 * the shortened labels are paired with a longer accessibility string.
 */
function markActiveSort() {
  for (const item of el("sortMenu").querySelectorAll("[data-sort]")) {
    item.setAttribute("aria-checked", String(item.dataset.sort === state.sort));
  }
  el("sortButton").title =
    state.sort === SORT.ALPHABETICAL ? "Sort alphabetically (A–Z)" : "Sort by collection time";
}

function setSortMenuOpen(open) {
  el("sortMenu").hidden = !open;
  el("sortButton").setAttribute("aria-expanded", String(open));
}

el("sortButton").addEventListener("click", (event) => {
  event.stopPropagation();
  setSortMenuOpen(el("sortMenu").hidden);
});

el("sortMenu").addEventListener("click", (event) => {
  const item = event.target.closest("button[data-sort]");
  if (!item) return;
  state.sort = item.dataset.sort;
  markActiveSort();
  setSortMenuOpen(false);
  chrome.storage.local.set({ wordbookSort: state.sort });
  renderList();
});

// Click anywhere else, or press Escape, closes the menu.
document.addEventListener("click", (event) => {
  if (el("sortMenu").hidden) return;
  if (event.target.closest(".sort-wrap")) return;
  setSortMenuOpen(false);
});

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && !el("sortMenu").hidden) {
    setSortMenuOpen(false);
    el("sortButton").focus();
  }
});

/**
 * Shows the sync button only when sync is actually configured.
 *
 * Saving sync settings verifies the bucket, so `enabled` being true means the
 * configuration worked at least once. Hiding it otherwise avoids a control
 * whose only possible outcome is "Not configured".
 */
async function refreshSyncButton() {
  const button = el("syncNow");
  try {
    const { settings } = await send("vocab:syncStatus");
    // `enabled` alone is not enough: a configuration saved before Save started
    // verifying can have the flag set with empty credentials, and a Sync button
    // that can only fail is worse than none.
    // Bucket is not required: an empty one means the reader's default, and the
    // settings page always stores the resolved value anyway.
    const configured = Boolean(
      settings &&
        settings.enabled &&
        settings.endpoint &&
        settings.accessKey &&
        settings.secretKey,
    );
    button.hidden = !configured;
  } catch {
    button.hidden = true;
  }
}

// Explicit rule: `hidden` otherwise loses to a `display` declaration.
el("syncNow").hidden = true;

el("syncNow").addEventListener("click", async () => {
  const button = el("syncNow");
  button.disabled = true;
  button.textContent = "Syncing…";
  try {
    const result = await send("vocab:syncNow");
    const failed = Array.isArray(result.failures) && result.failures.length > 0;
    button.textContent = result.skipped ? "Sync" : failed ? "Failed" : "Synced";
    if (failed) button.title = result.failures[0].error || "Sync failed";
    await reload({ keepSelection: true });
  } catch {
    button.textContent = "Failed";
  } finally {
    setTimeout(() => {
      button.disabled = false;
      button.textContent = "Sync";
    }, 1800);
  }
});

// Settings is a dialog inside this page rather than a separate tab. It is
// rendered here (and wired by options.js) so opening it never navigates away
// from the vocabulary list.
const settingsModal = el("settingsModal");

function openSettings() {
  settingsModal.hidden = false;
  if (typeof window.refreshSettings === "function") {
    window.refreshSettings().catch(() => {});
  }
}

function closeSettings() {
  settingsModal.hidden = true;
}

el("settings").addEventListener("click", openSettings);
el("settingsClose").addEventListener("click", closeSettings);
settingsModal.addEventListener("click", (event) => {
  if (event.target === settingsModal) closeSettings();
});
document.addEventListener("keydown", (event) => {
  if (event.key !== "Escape") return;
  const confirm = el("confirmDisable");
  if (confirm && !confirm.hidden) {
    confirm.hidden = true;
    return;
  }
  if (!settingsModal.hidden) closeSettings();
});

// Another tab changed the vocabulary.
chrome.runtime.onMessage.addListener((message) => {
  if (message && message.type === "vocab:countsChanged") reload({ keepSelection: true });
  return false;
});

/**
 * Sync settings changed in another extension page.
 *
 * `chrome.tabs.sendMessage` only reaches content scripts, so the settings page
 * could not tell this one anything. Storage events reach every extension page,
 * which is what keeps the Sync button honest when the switch is turned off.
 */
chrome.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && changes.syncSettings) refreshSyncButton();
});

// ---- boot ------------------------------------------------------------------

async function boot() {
  const stored = await chrome.storage.local.get("wordbookSort");
  if (stored.wordbookSort === SORT.ALPHABETICAL || stored.wordbookSort === SORT.RECENT) {
    state.sort = stored.wordbookSort;
  }
  markActiveSort();
  await refreshSyncButton();

  // Render local data first, then pull in the background. Opening the book is
  // exactly when stale data is most noticeable, but blocking the page on a
  // network round trip would make it feel broken when the bucket is slow.
  const wanted = new URL(location.href).searchParams.get("word");
  await reload({ keepSelection: false });
  if (wanted && state.words.some((w) => w.lemma === wanted)) {
    state.selected = wanted;
    renderAll();
  }

  if (!el("syncNow").hidden) {
    send("vocab:syncNow")
      .catch(() => {})
      .then(() => reload({ keepSelection: true }));
  }
}

boot().catch((error) => {
  detailEl.replaceChildren();
  const box = document.createElement("div");
  box.className = "placeholder";
  const heading = document.createElement("strong");
  heading.textContent = "Could not load the vocabulary book";
  box.append(heading, document.createTextNode(String(error)));
  detailEl.append(box);
});
