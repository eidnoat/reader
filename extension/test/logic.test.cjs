// Run with: node --test extension/
// These cover the pure helpers that must stay in lock-step with the Rust core.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

/** Loads a classic browser script into a VM context and returns its globals. */
function loadScript(file, globalName) {
  const source = fs.readFileSync(path.join(__dirname, "..", "src", file), "utf8");
  const sandbox = { self: {}, URL, console, RegExp, Map, Set, Array, String, Number };
  sandbox.self = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox, { filename: file });
  return sandbox[globalName];
}

const Locator = loadScript("locator.js", "ReaderVocabLocator");
// The dictionary layer replaced the standalone suffix rules; it needs the
// generated data loaded first, exactly like the content-script manifest order.
function loadDictionary() {
  const sandbox = { self: {}, console, URL, RegExp, Map, Set, Object, Array, String, Number, JSON };
  sandbox.self = sandbox;
  vm.createContext(sandbox);
  // dict.js now delegates to the service worker, so the resolver under test is
  // the dictionary layer plus a local shim matching background.js.
  for (const file of ["dict-data.js", "dictionary.js"]) {
    const source = fs.readFileSync(path.join(__dirname, "..", "src", file), "utf8");
    vm.runInContext(source, sandbox, { filename: file });
  }
  const dictionary = sandbox.ReaderVocabDictionary;
  // Same shape background.js returns for "vocab:resolve".
  const words = {
    WORD_SHAPE: /^[A-Za-z]+(?:['\u2019-][A-Za-z]+)*$/,
    resolveWord(text) {
      const raw = (text || "").trim();
      if (!raw) return null;
      const lemma = dictionary.lemmatize(raw);
      if (!lemma) return null;
      return { lemma, wordForm: raw, entry: dictionary.lookup(lemma) };
    },
    isCollectibleWord(text) {
      return this.resolveWord(text) !== null;
    },
  };
  return { dictionary, words };
}

let DICT_LAYER = null;
function dictionaryLayer() {
  if (!DICT_LAYER) DICT_LAYER = loadDictionary();
  return DICT_LAYER;
}

test("canonicalizeUrl strips tracking params and normalises the host", () => {
  const canonical = Locator.canonicalizeUrl(
    "https://WWW.Medium.com/@User/Post/?utm_source=x&utm_medium=y&fbclid=z&ref=hn&b=2&a=1#frag",
  );
  assert.equal(canonical, "https://medium.com/@User/Post?a=1&b=2");
});

test("canonicalizeUrl treats different tracking params as the same page", () => {
  const a = Locator.canonicalizeUrl("https://example.com/a?utm_source=twitter");
  const b = Locator.canonicalizeUrl("https://example.com/a?utm_campaign=news");
  assert.equal(a, b);
});

test("canonicalizeUrl rejects non-http schemes", () => {
  assert.equal(Locator.canonicalizeUrl("ftp://example.com/a"), null);
  assert.equal(Locator.canonicalizeUrl("chrome://extensions"), null);
  assert.equal(Locator.canonicalizeUrl("not a url"), null);
});

test("canonicalizeUrl keeps the root path but drops trailing slashes", () => {
  assert.equal(Locator.canonicalizeUrl("https://example.com/"), "https://example.com/");
  assert.equal(Locator.canonicalizeUrl("https://example.com/a/b/"), "https://example.com/a/b");
});

test("siteBookId uses the registrable domain without www", () => {
  assert.equal(Locator.siteBookId("https://www.medium.com/a"), "web:medium.com");
  assert.equal(Locator.siteBookId("https://zenn.dev/x"), "web:zenn.dev");
});

test("subdomains of one site share a single book", () => {
  // Reported bug: the card labelled an English Wikipedia article
  // "en.wikipedia.org". Every language edition is the same site.
  for (const url of [
    "https://en.wikipedia.org/wiki/Vocabulary",
    "https://zh.wikipedia.org/wiki/X",
    "https://ja.wikipedia.org/wiki/Y",
    "https://www.wikipedia.org/",
  ]) {
    assert.equal(Locator.siteHost(url), "wikipedia.org", url);
  }
  assert.equal(Locator.siteHost("https://news.ycombinator.com/item?id=1"), "ycombinator.com");
  assert.equal(Locator.siteHost("https://m.zhihu.com/q"), "zhihu.com");
});

test("multi-label public suffixes keep their registrable domain", () => {
  assert.equal(Locator.siteHost("https://blog.example.co.uk/p"), "example.co.uk");
  assert.equal(Locator.siteHost("https://www.example.co.uk/p"), "example.co.uk");
  assert.equal(Locator.siteHost("https://shop.example.com.au/p"), "example.com.au");
});

test("shared hosting keeps the owner label", () => {
  // Each user is a separate site, so folding to github.io would merge unrelated
  // blogs into one book.
  assert.equal(Locator.siteHost("https://user.github.io/repo"), "user.github.io");
  assert.equal(Locator.siteHost("https://docs.github.io/x"), "docs.github.io");
  assert.equal(Locator.siteHost("https://someone.substack.com/p"), "someone.substack.com");
});

test("a bare host is returned unchanged", () => {
  assert.equal(Locator.siteHost("https://medium.com/a"), "medium.com");
  assert.equal(Locator.siteHost("http://localhost:3000/a"), "localhost");
  assert.equal(Locator.siteHost("not a url"), "");
});

test("buildWebLocator produces the four-segment wire format", () => {
  const locator = Locator.buildWebLocator({
    canonicalUrl: "https://medium.com/a",
    anchor: "p3f2a1b8",
    title: "How I Learned Rust",
  });
  assert.equal(locator, "web|https://medium.com/a|p3f2a1b8|How I Learned Rust");
});

test("an empty title still yields four segments", () => {
  const locator = Locator.buildWebLocator({
    canonicalUrl: "https://x.com/a",
    anchor: "p1",
    title: "",
  });
  assert.equal(locator, "web|https://x.com/a|p1|");
});

test("titles cannot break the segment count", () => {
  const locator = Locator.buildWebLocator({
    canonicalUrl: "https://x.com/a",
    anchor: "p1",
    title: "Part 1 | Part 2",
  });
  assert.equal(locator.split("|").length, 4);
  // The raw bar is replaced by its full-width variant.
  assert.ok(locator.includes("\uff5c"));
});

test("parseWebLocator round-trips a built locator", () => {
  const built = Locator.buildWebLocator({
    canonicalUrl: "https://medium.com/a",
    anchor: "p3f2a1b8",
    title: "Title",
  });
  // Field-by-field: the parsed object comes from another VM realm, so
  // deepStrictEqual would fail on prototype identity alone.
  const parsed = Locator.parseWebLocator(built);
  assert.equal(parsed.url, "https://medium.com/a");
  assert.equal(parsed.anchor, "p3f2a1b8");
  assert.equal(parsed.title, "Title");
});

test("parseWebLocator ignores native locators", () => {
  assert.equal(Locator.parseWebLocator("range:12:34"), null);
  assert.equal(Locator.parseWebLocator("pdf:3:12:34"), null);
  assert.equal(Locator.parseWebLocator(""), null);
});

test("paragraphAnchor is stable for identical text", () => {
  const a = Locator.fnv1a32("It was ubiquitous.");
  const b = Locator.fnv1a32("It was ubiquitous.");
  assert.equal(a, b);
  assert.notEqual(a, Locator.fnv1a32("Something else entirely."));
});

test("urlPathLabel drops the leading and trailing slashes", () => {
  assert.equal(Locator.urlPathLabel("https://example.com/docs/setup/"), "docs/setup");
  assert.equal(Locator.urlPathLabel("https://example.com/"), "");
});

test("lemmatize matches the Rust core for independent headwords", () => {
  const { dictionary } = dictionaryLayer();
  // `reader-dict` checks dict.word first, so these stay themselves. Note that
  // `running` is also an independent ECDICT headword, which is why collecting
  // it yields the lemma `running` rather than `run` -- a deliberate quirk of
  // the native app that the browser must reproduce exactly.
  for (const word of ["found", "rose", "left", "saw", "glass", "status", "basis", "running"]) {
    assert.equal(dictionary.lemmatize(word), word, word);
  }
});

test("lemmatize matches the Rust core for inflected forms", () => {
  const { dictionary } = dictionaryLayer();
  // Expected values come from the same SQL `reader-dict` runs against
  // dict.sqlite, so a drift here means the browser and native apps disagree.
  const expected = {
    ran: "run",
    runs: "run",
    studies: "study",
    cities: "city",
    stopped: "stop",
    boxes: "box",
    places: "place",
    being: "be",
    was: "be",
    went: "go",
    bigger: "big",
    happiest: "happy",
  };
  for (const [word, lemma] of Object.entries(expected)) {
    assert.equal(dictionary.lemmatize(word), lemma, word);
  }
});

test("lemmatize prefers the more frequent lemma for -ves", () => {
  const { dictionary } = dictionaryLayer();
  // `lives` maps to life (rank 114) and live (rank 210); rank wins.
  assert.equal(dictionary.lemmatize("lives"), "life");
  assert.equal(dictionary.lemmatize("knives"), "knife");
});

test("lemmatize rejects text that is not an English word", () => {
  const { dictionary } = dictionaryLayer();
  // `run.` is deliberately absent: trailing punctuation is trimmed by
  // normalizeWord, matching `reader-dict`, so it resolves to `run`.
  for (const bad of ["", "123", "ubiquitouss", "中文"]) {
    assert.equal(dictionary.lemmatize(bad), null, JSON.stringify(bad));
  }
  // Trailing punctuation is trimmed, matching `reader-dict`.
  assert.equal(dictionary.lemmatize("run."), "run");
  // Multi-word input falls back to its last token, again matching
  // `candidate_forms`. The UI never offers such a selection, but the helper
  // must not diverge from the core if it is ever called directly.
  assert.equal(dictionary.lemmatize("two words here"), "here");
});

test("normalizeWord trims punctuation and lowercases", () => {
  const { dictionary } = dictionaryLayer();
  assert.equal(dictionary.normalizeWord("  Running.  "), "running");
  assert.equal(dictionary.normalizeWord('"Ubiquitous"'), "ubiquitous");
});

test("lookup returns phonetic, grouped senses and examples", () => {
  const { dictionary } = dictionaryLayer();
  const entry = dictionary.lookup("run");
  assert.ok(entry, "run must exist in the dictionary");
  assert.ok(entry.phonetic && entry.phonetic.length > 0);
  assert.ok(entry.senses.length >= 1);
  assert.ok(entry.senses.every((s) => Array.isArray(s.meanings)));
  assert.ok(entry.examples.length >= 1, "the build kept Tatoeba examples");
  assert.ok(entry.examples[0].en.length > 0);
});

test("normalizeSenses lifts embedded POS markers out of other senses", () => {
  const { dictionary } = dictionaryLayer();
  const senses = dictionary.normalizeSenses([
    ["n.", ["砖块, 积木"]],
    ["other", ["a. 用砖做的", "[经] 估价, 计价, 评价"]],
    ["vt.", ["用砖造, 用砖砌"]],
  ]);
  assert.deepEqual(JSON.parse(JSON.stringify(senses)), [
    { pos: "n.", meanings: ["砖块, 积木"] },
    { pos: "a.", meanings: ["用砖做的"] },
    { pos: "", meanings: ["[经] 估价, 计价, 评价"] },
    { pos: "vt.", meanings: ["用砖造, 用砖砌"] },
  ]);
});

test("lookup returns null for unknown words", () => {
  const { dictionary } = dictionaryLayer();
  assert.equal(dictionary.lookup("zzzznotaword"), null);
});

test("formsForLemma lists the inflections used by the marker pass", () => {
  const { dictionary } = dictionaryLayer();
  const forms = dictionary.formsForLemma("run");
  assert.ok(forms.includes("run"));
  assert.ok(forms.includes("running"));
  assert.ok(forms.includes("ran"));
});

test("resolveWord returns lemma, surface form and entry", () => {
  const { words } = dictionaryLayer();
  // `stopped` is a pure inflection: no independent headword, so the reverse
  // index resolves it to `stop`.
  const resolved = words.resolveWord("Stopped");
  assert.equal(resolved.lemma, "stop");
  assert.equal(resolved.wordForm, "Stopped");
  assert.ok(resolved.entry, "the card needs the entry for senses");

  // `Running` is its own headword in this dictionary, so it stays as-is.
  assert.equal(words.resolveWord("Running").lemma, "running");
});

test("resolveWord refuses words the dictionary cannot resolve", () => {
  const { words } = dictionaryLayer();
  assert.equal(words.resolveWord("ubiquitouss"), null);
  assert.equal(words.resolveWord("123"), null);
});

test("hyphenated text is structurally allowed but must still be a headword", () => {
  const { words, dictionary } = dictionaryLayer();
  // The shape check permits hyphens (bridge.js tokenises them), but this
  // ECDICT build has no hyphenated headwords at all, so the dictionary is what
  // actually rejects them. Both layers are exercised here so a future dictionary
  // that does carry compounds starts working with no code change.
  const hasHyphenHeadwords = Object.keys(dictionary.lookup("well-known") || {}).length > 0;
  assert.equal(words.WORD_SHAPE.test("well-known"), true);
  assert.equal(words.isCollectibleWord("well-known"), hasHyphenHeadwords);
});

// ---- sentence window (drives the stored context) ----------------------------

test("sentenceWindow widens to the enclosing sentence", () => {
  const text = "First sentence. It was ubiquitous in code. Third one.";
  const start = text.indexOf("ubiquitous");
  const win = Locator.sentenceWindow(text, start, start + "ubiquitous".length, 0);
  assert.equal(win.contextText, "It was ubiquitous in code.");
  assert.equal(win.contextText.slice(win.contextStart, win.contextEnd), "ubiquitous");
});

test("sentenceWindow pads with neighbouring text within the radius", () => {
  const text = "Alpha. Beta gamma. Delta epsilon.";
  const start = text.indexOf("gamma");
  const win = Locator.sentenceWindow(text, start, start + 5, 40);
  assert.ok(win.contextText.includes("Alpha."));
  assert.ok(win.contextText.includes("Delta"));
  assert.equal(win.contextText.slice(win.contextStart, win.contextEnd), "gamma");
});

test("sentenceWindow offsets stay correct when the window is clamped at 0", () => {
  const text = "Ubiquitous is the first word here.";
  const win = Locator.sentenceWindow(text, 0, 10, 100);
  assert.equal(win.contextText.slice(win.contextStart, win.contextEnd), "Ubiquitous");
});

test("sentenceWindow handles a selection at the very end", () => {
  const text = "Something happened. Last word";
  const start = text.indexOf("word");
  const win = Locator.sentenceWindow(text, start, start + 4, 10);
  assert.equal(win.contextText.slice(win.contextStart, win.contextEnd), "word");
});

test("sentenceWindow rejects impossible offsets", () => {
  const win = Locator.sentenceWindow("abc", 2, 1, 10);
  assert.equal(win.contextText, null);
  assert.equal(win.contextStart, null);
  assert.equal(win.sentence, null);
});

test("sentenceWindow returns the single sentence, not the padded window", () => {
  const text = "Alpha one. Beta two with gamma here. Delta three.";
  const start = text.indexOf("gamma");
  const win = Locator.sentenceWindow(text, start, start + 5, 160);
  // The stored source must be exactly the sentence, even though the context
  // window reaches into the neighbouring sentences.
  assert.equal(win.sentence, "Beta two with gamma here.");
  assert.ok(win.contextText.includes("Alpha"));
  assert.ok(win.contextText.includes("Delta"));
});

test("sentenceWindow truncates a very long sentence to 500 chars", () => {
  const long = `${"word ".repeat(200)}end.`;
  const win = Locator.sentenceWindow(long, 0, 4, 0);
  assert.equal(win.sentence.length, Locator.MAX_SENTENCE_CHARS);
});

// ---- sentence anchors ------------------------------------------------------

test("a word in a different sentence is a different source", () => {
  // Reported case: collecting "the" in the first sentence of a long <p> marked
  // "the" anywhere else in that paragraph as already collected, because the
  // anchor hashed the whole paragraph.
  const text =
    "A vocabulary is a set of words. It is also the set of words known to an individual. " +
    "The word vocabulary is central to this article.";
  const first = text.indexOf("vocabulary");
  const last = text.lastIndexOf("vocabulary");
  const a = Locator.sentenceAnchor(text, first, first + 10);
  const b = Locator.sentenceAnchor(text, last, last + 10);
  assert.notEqual(a, b, "different sentences must hash differently");
});

test("any word inside one sentence shares its anchor", () => {
  const text = "It is also the set of words known to an individual.";
  const also = text.indexOf("also");
  const individual = text.indexOf("individual");
  assert.equal(
    Locator.sentenceAnchor(text, also, also + 4),
    Locator.sentenceAnchor(text, individual, individual + 10),
    "the source is the sentence, so position within it is irrelevant",
  );
});

test("the sentence anchor is unaffected by surrounding whitespace", () => {
  const text = "First one.   Second sentence here.   Third.";
  const at = text.indexOf("Second");
  const a = Locator.sentenceAnchor(text, at, at + 6);
  // Same sentence reached from a different offset, with the runs of spaces.
  const b = Locator.sentenceAnchor(text, text.indexOf("here"), text.indexOf("here") + 4);
  assert.equal(a, b);
});

test("an unmeasurable selection falls back rather than throwing", () => {
  const text = "Short.";
  assert.equal(Locator.sentenceAnchor(text, 99, 120), "p0");
  assert.equal(Locator.sentenceAnchor(text, 3, 1), "p0");
});




test("any word inside one sentence shares its anchor", () => {
  const text = "It is also the set of words known to an individual.";
  const also = text.indexOf("also");
  const individual = text.indexOf("individual");
  assert.equal(
    Locator.sentenceAnchor(text, also, also + 4),
    Locator.sentenceAnchor(text, individual, individual + 10),
    "the source is the sentence, so position within it is irrelevant",
  );
});

test("an unmeasurable selection falls back rather than throwing", () => {
  const text = "Short.";
  assert.equal(Locator.sentenceAnchor(text, 99, 120), "p0");
  assert.equal(Locator.sentenceAnchor(text, 3, 1), "p0");
});

// ---- source identity scope -------------------------------------------------

test("the same sentence on two pages of one site is two sources", () => {
  // Deduplication is (lemma, bookId, locator) on the core side, and the locator
  // carries the *full* canonical URL -- the site book only groups sources, it
  // never decides identity. So the same sentence on two articles of one
  // wikipedia are separate sources, not one.
  const sentence = "A vocabulary is a set of words.";
  const anchor = Locator.sentenceAnchor(sentence, 2, 12);

  const pageA = Locator.buildWebLocator({
    canonicalUrl: "https://en.wikipedia.org/wiki/Vocabulary",
    anchor,
    title: "Vocabulary",
  });
  const pageB = Locator.buildWebLocator({
    canonicalUrl: "https://en.wikipedia.org/wiki/Semantics",
    anchor,
    title: "Semantics",
  });

  assert.notEqual(pageA, pageB, "different pages must not share a locator");
  // Both belong to the same site book, which is only a grouping dimension.
  assert.equal(
    Locator.siteBookId("https://en.wikipedia.org/wiki/Vocabulary"),
    Locator.siteBookId("https://en.wikipedia.org/wiki/Semantics"),
  );
});

test("the same sentence on one page is one source", () => {
  // Accepted behaviour: an identical sentence -- a reused quote, a boilerplate
  // line -- is the same context on that page, wherever it appears.
  const sentence = "It is used widely.";
  const a = Locator.sentenceAnchor(sentence, 0, 4);
  const b = Locator.sentenceAnchor(sentence, 0, 4);
  assert.equal(a, b);

  const url = "https://example.com/article";
  assert.equal(
    Locator.buildWebLocator({ canonicalUrl: url, anchor: a, title: "T" }),
    Locator.buildWebLocator({ canonicalUrl: url, anchor: b, title: "T" }),
  );
});

test("a different sentence on one page is a different source", () => {
  // The original bug: paragraph-level anchoring made every word in a long <p>
  // the same source.
  const para =
    "A vocabulary is a set of words. It is also the set of words known to an individual.";
  const first = para.indexOf("set");
  const second = para.lastIndexOf("set");
  assert.notEqual(
    Locator.sentenceAnchor(para, first, first + 3),
    Locator.sentenceAnchor(para, second, second + 3),
  );
});
