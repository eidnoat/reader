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
const Dict = loadScript("dict.js", "ReaderVocabDict");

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

test("siteBookId uses the bare host without www", () => {
  assert.equal(Locator.siteBookId("https://www.medium.com/a"), "web:medium.com");
  assert.equal(Locator.siteBookId("https://zenn.dev/x"), "web:zenn.dev");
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

test("isCollectibleWord accepts single English words", () => {
  for (const word of ["run", "ubiquitous", "don't", "mother-in-law".slice(0, 0) + "don\u2019t"]) {
    assert.equal(Dict.isCollectibleWord(word), true, word);
  }
});

test("isCollectibleWord rejects sentences, numbers and punctuation", () => {
  for (const bad of ["two words", "run.", "123", "run!", "", "a"]) {
    assert.equal(Dict.isCollectibleWord(bad), false, bad);
  }
});

test("lemmaCandidates covers the common suffixes", () => {
  const cases = [
    ["running", "run"],
    ["runs", "run"],
    ["stopped", "stop"],
    ["studies", "study"],
    ["cities", "city"],
    ["running", "run"],
  ];
  for (const [surface, expected] of cases) {
    const candidates = Dict.lemmaCandidates(surface);
    assert.ok(candidates.includes(expected), `${surface} -> ${expected} (${candidates})`);
  }
});

test("lemmaCandidates puts the surface form first", () => {
  assert.equal(Dict.lemmaCandidates("ran")[0], "ran");
});

test("lemmaCandidates handles -ves as both -f and -fe", () => {
  // `lives` may be `life` or `live`; the dictionary decides, we offer both.
  assert.ok(Dict.lemmaCandidates("lives").includes("life"));
  assert.ok(Dict.lemmaCandidates("lives").includes("lif"));
  assert.ok(Dict.lemmaCandidates("knives").includes("knife"));
  assert.ok(Dict.lemmaCandidates("wolves").includes("wolf"));
});

test("lemmaCandidates offers the +e form for -es", () => {
  assert.ok(Dict.lemmaCandidates("boxes").includes("box"));
  assert.ok(Dict.lemmaCandidates("places").includes("place"));
});

test("lemmaCandidates leaves non-plural -s endings alone", () => {
  for (const word of ["glass", "status", "basis"]) {
    const candidates = Dict.lemmaCandidates(word);
    assert.equal(candidates.length, 1, `${word} -> ${candidates}`);
  }
});

test("isCollectibleWord accepts hyphenated compounds", () => {
  for (const word of ["well-known", "mother-in-law", "self-esteem"]) {
    assert.equal(Dict.isCollectibleWord(word), true, word);
  }
});

test("isCollectibleWord still rejects non-words", () => {
  for (const bad of ["a-", "-run", "run--on", "1-2", "-"]) {
    assert.equal(Dict.isCollectibleWord(bad), false, bad);
  }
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
});
