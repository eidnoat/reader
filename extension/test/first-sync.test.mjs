// First-time configuration: what happens to words already on both sides.
//
// There is no "first sync" special case anywhere -- the same union + LWW pass
// runs every time. These tests pin that down, because a merge that silently
// dropped local words would look like data loss the moment sync is enabled.

import { test } from "node:test";
import assert from "node:assert/strict";

import { mergeVocabEntries, mergeWordStatuses } from "../src/sync.js";

const entry = (id, lemma, at, extra = {}) => ({
  entryId: id,
  lemma,
  wordForm: lemma,
  bookId: "web:wikipedia.org",
  locator: `web|https://wikipedia.org/a|${id}|T`,
  sentence: `${lemma} sentence`,
  createdAt: at,
  updatedAt: at,
  deletedAt: null,
  ...extra,
});

test("local and remote words are unioned by entryId", () => {
  const local = [entry("local-1", "directly", 100)];
  const remote = [entry("app-1", "problem", 200)];
  const { merged, localChanged, remoteChanged } = mergeVocabEntries(local, remote);
  assert.deepEqual(
    merged.map((m) => m.lemma).sort(),
    ["directly", "problem"],
    "neither side is discarded",
  );
  assert.equal(localChanged, true, "the browser gains the app's word");
  assert.equal(remoteChanged, true, "the bucket gains the browser's word");
});

test("the same source on both sides keeps the newer edit", () => {
  const local = [entry("shared", "word", 50, { sentence: "browser version" })];
  const remote = [entry("shared", "word", 80, { sentence: "app version" })];
  const { merged } = mergeVocabEntries(local, remote);
  assert.equal(merged.length, 1);
  assert.equal(merged[0].sentence, "app version");
});

test("a newer local edit wins over an older remote copy", () => {
  const local = [entry("shared", "word", 90, { sentence: "browser version" })];
  const remote = [entry("shared", "word", 80, { sentence: "app version" })];
  const { merged, remoteChanged } = mergeVocabEntries(local, remote);
  assert.equal(merged[0].sentence, "browser version");
  assert.equal(remoteChanged, true, "the bucket is updated from the browser");
});

test("a deletion made on one side is not resurrected by the other", () => {
  const local = [entry("gone", "word", 100, { deletedAt: 100 })];
  const remote = [entry("gone", "word", 40)];
  const { merged } = mergeVocabEntries(local, remote);
  assert.equal(merged[0].deletedAt, 100, "the tombstone survives the merge");
});

test("mastery is merged per lemma, newest wins", () => {
  const local = [
    { lemma: "directly", masteredAt: 90, updatedAt: 90 },
    { lemma: "problem", masteredAt: 30, updatedAt: 30 },
  ];
  const remote = [
    { lemma: "directly", masteredAt: null, updatedAt: 10 },
    { lemma: "problem", masteredAt: 60, updatedAt: 60 },
  ];
  const { merged } = mergeWordStatuses(local, remote);
  const byLemma = Object.fromEntries(merged.map((w) => [w.lemma, w.masteredAt]));
  assert.equal(byLemma.directly, 90, "local edit is newer");
  assert.equal(byLemma.problem, 60, "remote edit is newer");
});

test("enabling sync on a non-empty book loses nothing", () => {
  // The realistic case: a browser with 3 words, a bucket with 2 others, one
  // word collected on both devices from the same page.
  const local = [
    entry("l1", "alpha", 10),
    entry("l2", "beta", 20),
    entry("shared", "gamma", 30, { sentence: "browser" }),
  ];
  const remote = [entry("r1", "delta", 40), entry("shared", "gamma", 35, { sentence: "app" })];

  const { merged } = mergeVocabEntries(local, remote);
  const lemmas = merged.map((m) => m.lemma).sort();
  assert.deepEqual(lemmas, ["alpha", "beta", "delta", "gamma"]);
  assert.equal(merged.find((m) => m.entryId === "shared").sentence, "app");
});
