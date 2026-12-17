// Run with: node --test extension/test/
// Covers the LWW rules that must match `reader-sync::merge_vocab_entries`.

import { test } from "node:test";
import assert from "node:assert/strict";

import {
  mergeVocabEntries,
  mergeWordStatuses,
  buildRemoteState,
  readRemoteEntries,
  buildRemoteWordStatuses,
  readRemoteWordStatuses,
} from "../src/sync.js";

const entry = (id, updatedAt, extra = {}) => ({
  entryId: id,
  lemma: "run",
  wordForm: "run",
  bookId: "web:medium.com",
  locator: "web|https://medium.com/a|p1|T",
  sentence: "A sentence.",
  createdAt: 1,
  updatedAt,
  deletedAt: null,
  ...extra,
});

test("remote entries missing locally are pulled in", () => {
  const local = [entry("a", 10)];
  const remote = [entry("a", 10), entry("b", 20)];
  const { merged, localChanged, remoteChanged } = mergeVocabEntries(local, remote);
  assert.equal(merged.length, 2);
  assert.equal(localChanged, true);
  // `remoteChanged` only flips when a *local* entry is missing remotely; `a`
  // exists on both sides, so nothing needs uploading.
  assert.equal(remoteChanged, false);
});

test("the newer side wins on a conflicting entryId", () => {
  const local = [entry("a", 10, { sentence: "local" })];
  const remote = [entry("a", 20, { sentence: "remote" })];
  const { merged, localChanged } = mergeVocabEntries(local, remote);
  assert.equal(merged[0].sentence, "remote");
  assert.equal(localChanged, true);
});

test("an older remote copy does not overwrite the local one", () => {
  const local = [entry("a", 30, { sentence: "local" })];
  const remote = [entry("a", 20, { sentence: "remote" })];
  const { merged, localChanged, remoteChanged } = mergeVocabEntries(local, remote);
  assert.equal(merged[0].sentence, "local");
  assert.equal(localChanged, false);
  assert.equal(remoteChanged, true, "the remote needs the newer local copy");
});

test("soft deletions propagate instead of being resurrected", () => {
  const local = [entry("a", 40, { deletedAt: 40 })];
  const remote = [entry("a", 10)];
  const { merged } = mergeVocabEntries(local, remote);
  assert.equal(merged[0].deletedAt, 40, "the tombstone must win");
});

test("merged output is sorted by entryId for a stable upload payload", () => {
  const local = [entry("c", 1), entry("a", 1)];
  const remote = [entry("b", 1)];
  const { merged } = mergeVocabEntries(local, remote);
  assert.deepEqual(
    merged.map((e) => e.entryId),
    ["a", "b", "c"],
  );
});

test("merging identical sides changes nothing", () => {
  const same = [entry("a", 10), entry("b", 20)];
  const { localChanged, remoteChanged } = mergeVocabEntries(same, same);
  assert.equal(localChanged, false);
  assert.equal(remoteChanged, false);
});

test("word statuses merge by lemma with LWW", () => {
  const local = [{ lemma: "run", masteredAt: 50, updatedAt: 50 }];
  const remote = [
    { lemma: "run", masteredAt: null, updatedAt: 10 },
    { lemma: "walk", masteredAt: 80, updatedAt: 80 },
  ];
  const { merged, localChanged, remoteChanged } = mergeWordStatuses(local, remote);
  const byLemma = Object.fromEntries(merged.map((w) => [w.lemma, w]));
  assert.equal(byLemma.run.masteredAt, 50, "local is newer");
  assert.equal(byLemma.walk.masteredAt, 80, "remote-only lemma is pulled");
  assert.equal(localChanged, true);
  assert.equal(remoteChanged, true);
});

test("un-mastering propagates (masteredAt becomes null)", () => {
  const local = [{ lemma: "run", masteredAt: null, updatedAt: 60 }];
  const remote = [{ lemma: "run", masteredAt: 50, updatedAt: 20 }];
  const { merged } = mergeWordStatuses(local, remote);
  assert.equal(merged[0].masteredAt, null);
});

test("remote payload shapes match the Rust structs", () => {
  const state = buildRemoteState([entry("a", 1)]);
  assert.deepEqual(Object.keys(state), ["vocabEntries"]);
  assert.equal(readRemoteEntries(state).length, 1);

  const statuses = buildRemoteWordStatuses([{ lemma: "run", masteredAt: null, updatedAt: 1 }]);
  assert.deepEqual(Object.keys(statuses), ["words"]);
  assert.equal(readRemoteWordStatuses(statuses).length, 1);
});

test("buildRemoteState preserves the other fields of a book's state", () => {
  // A real book's state.json carries progress, notes and preferences; writing
  // only vocabEntries would wipe them.
  const base = {
    progress: { bookId: "book-1", fraction: 0.4 },
    notes: [{ noteId: "n1" }],
    ttsRate: 1.2,
    vocabEntries: [entry("old", 1)],
  };
  const merged = buildRemoteState([entry("a", 1)], base);
  assert.deepEqual(merged.progress, base.progress);
  assert.deepEqual(merged.notes, base.notes);
  assert.equal(merged.ttsRate, 1.2);
  assert.equal(merged.vocabEntries.length, 1);
  assert.equal(merged.vocabEntries[0].entryId, "a");
  // The base object is not mutated in place.
  assert.equal(base.vocabEntries[0].entryId, "old");
});

test("buildRemoteState tolerates a missing or odd base", () => {
  assert.deepEqual(Object.keys(buildRemoteState([])), ["vocabEntries"]);
  assert.deepEqual(Object.keys(buildRemoteState([], null)), ["vocabEntries"]);
  assert.deepEqual(Object.keys(buildRemoteState([], "junk")), ["vocabEntries"]);
  assert.deepEqual(Object.keys(buildRemoteState([], [1, 2])), ["vocabEntries"]);
});

test("a missing or malformed remote payload reads as empty", () => {
  assert.deepEqual(readRemoteEntries(null), []);
  assert.deepEqual(readRemoteEntries({}), []);
  assert.deepEqual(readRemoteWordStatuses(undefined), []);
});
