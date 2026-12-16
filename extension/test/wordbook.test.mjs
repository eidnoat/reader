// Vocabulary list shaping: search, filter, sort and citation formatting.
// These mirror the native vocabulary book's three controls.

import { test } from "node:test";
import assert from "node:assert/strict";

import {
  SORT,
  STATUS,
  filterByStatus,
  searchWords,
  shapeWords,
  sortWords,
  sourceDomain,
  sourceTitle,
  statusCounts,
} from "../src/wordbook.js";

const word = (lemma, { mastered = false, at = 0, count = 1 } = {}) => ({
  lemma,
  mastered,
  lastCreatedAt: at,
  count,
  sources: [],
});

const SAMPLE = [
  word("run", { at: 300 }),
  word("Ubiquitous", { at: 100 }),
  word("went", { mastered: true, at: 200 }),
  word("apple", { at: 400 }),
];

test("search is a case-insensitive substring of the lemma", () => {
  assert.deepEqual(
    searchWords(SAMPLE, "ubi").map((w) => w.lemma),
    ["Ubiquitous"],
  );
  // Case-insensitive in both directions: "UBI" matches "Ubiquitous".
  assert.deepEqual(
    searchWords(SAMPLE, "UBI").map((w) => w.lemma),
    ["Ubiquitous"],
  );
  assert.equal(searchWords(SAMPLE, "  ").length, SAMPLE.length, "blank query keeps all");
});

test("status filter separates learning from mastered", () => {
  assert.equal(filterByStatus(SAMPLE, STATUS.ALL).length, 4);
  assert.deepEqual(
    filterByStatus(SAMPLE, STATUS.MASTERED).map((w) => w.lemma),
    ["went"],
  );
  assert.deepEqual(
    filterByStatus(SAMPLE, STATUS.LEARNING).map((w) => w.lemma).sort(),
    ["apple", "run", "Ubiquitous"].sort(),
  );
});

test("recent sorting is newest first and stable on ties", () => {
  const sorted = sortWords(SAMPLE, SORT.RECENT).map((w) => w.lemma);
  assert.deepEqual(sorted, ["apple", "run", "went", "Ubiquitous"]);

  const tied = [word("b", { at: 5 }), word("a", { at: 5 })];
  assert.deepEqual(
    sortWords(tied, SORT.RECENT).map((w) => w.lemma),
    ["a", "b"],
    "ties fall back to the lemma so the order does not wobble",
  );
});

test("alphabetical sorting is case-insensitive", () => {
  const sorted = sortWords(SAMPLE, SORT.ALPHABETICAL).map((w) => w.lemma);
  assert.deepEqual(sorted, ["apple", "run", "Ubiquitous", "went"]);
});

test("sorting never mutates the input", () => {
  const original = SAMPLE.map((w) => w.lemma);
  sortWords(SAMPLE, SORT.ALPHABETICAL);
  assert.deepEqual(
    SAMPLE.map((w) => w.lemma),
    original,
  );
});

test("shapeWords applies search, then filter, then sort", () => {
  const words = [
    word("running", { at: 1 }),
    word("runner", { mastered: true, at: 2 }),
    word("walk", { at: 3 }),
  ];
  const shaped = shapeWords(words, {
    query: "run",
    status: STATUS.MASTERED,
    sort: SORT.ALPHABETICAL,
  });
  assert.deepEqual(
    shaped.map((w) => w.lemma),
    ["runner"],
  );
});

test("statusCounts reports all, learning and mastered", () => {
  assert.deepEqual(statusCounts(SAMPLE), { all: 4, learning: 3, mastered: 1 });
  assert.deepEqual(statusCounts([]), { all: 0, learning: 0, mastered: 0 });
});

test("sourceDomain strips the site-book prefix", () => {
  assert.equal(sourceDomain("web:wikipedia.org"), "wikipedia.org");
  assert.equal(sourceDomain("web:medium.com"), "medium.com");
  assert.equal(sourceDomain(""), "");
});

test("sourceTitle reads the title segment of a web locator", () => {
  assert.equal(
    sourceTitle("web|https://en.wikipedia.org/wiki/X|p3f2a1b8|Vocabulary"),
    "Vocabulary",
  );
});

test("sourceTitle falls back to the URL path", () => {
  assert.equal(sourceTitle("web|https://example.com/docs/setup||"), "docs/setup");
  assert.equal(sourceTitle("web|https://example.com/|p1|"), "");
});

test("sourceTitle ignores native locators", () => {
  assert.equal(sourceTitle("range:12:34"), "");
  assert.equal(sourceTitle("pdf:3:12:34"), "");
  assert.equal(sourceTitle(""), "");
});
