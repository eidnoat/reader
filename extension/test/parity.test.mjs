// The browser's merge against the reader's, on one shared case.
//
// The Rust side runs the identical fixture in
// `reader-sync::engine::tests::merge_vocab_entries_matches_the_browser_port`.
// Keeping the two in step matters more than either implementation being
// clever: a divergence lets one side drop a word the other kept.

import { test } from "node:test";
import assert from "node:assert/strict";

import { mergeVocabEntries, mergeWordStatuses } from "../src/sync.js";

const entry = (id, updatedAt, sentence, deletedAt = null) => ({
  entryId: id,
  lemma: "word",
  wordForm: "word",
  bookId: "web:x.com",
  sectionIndex: 0,
  locator: `web|https://x.com/a|${id}|T`,
  sentence,
  createdAt: updatedAt,
  updatedAt,
  deletedAt,
});

const LOCAL = [
  entry("local-only", 10, "l"),
  entry("shared-newer-local", 50, "browser"),
  entry("shared-newer-remote", 20, "old"),
  entry("deleted-locally", 90, "gone", 90),
  entry("shared-equal", 70, "same"),
];
const REMOTE = [
  entry("remote-only", 30, "r"),
  entry("shared-newer-local", 40, "app"),
  entry("shared-newer-remote", 60, "new"),
  entry("deleted-locally", 80, "resurrect-me"),
  entry("shared-equal", 70, "same"),
];

test("matches the reader's merge on the shared fixture", () => {
  const { merged, localChanged, remoteChanged } = mergeVocabEntries(LOCAL, REMOTE);
  const byId = Object.fromEntries(merged.map((e) => [e.entryId, e]));

  // Union by entryId.
  assert.equal(merged.length, 6);
  assert.ok(byId["local-only"]);
  assert.ok(byId["remote-only"]);

  // Newer side wins, in both directions.
  assert.equal(byId["shared-newer-local"].sentence, "browser");
  assert.equal(byId["shared-newer-remote"].sentence, "new");

  // Equal timestamps keep the local copy.
  assert.equal(byId["shared-equal"].sentence, "same");

  // A tombstone is not resurrected.
  assert.equal(byId["deleted-locally"].deletedAt, 90);

  assert.equal(localChanged, true);
  assert.equal(remoteChanged, true);

  // Sorted so repeated merges are byte-identical.
  const ids = merged.map((e) => e.entryId);
  assert.deepEqual(ids, [...ids].sort());
});

test("mastery matches the reader on equal timestamps", () => {
  // `merge_vocab_word_statuses` has one extra rule beyond plain LWW: when the
  // timestamps are equal, a mastered state beats a learning one. The browser
  // port was missing it, which could leave the two devices disagreeing.
  const local = [
    { lemma: "equal-remote-mastered", masteredAt: null, updatedAt: 100 },
    { lemma: "equal-local-mastered", masteredAt: 100, updatedAt: 100 },
    { lemma: "equal-both-null", masteredAt: null, updatedAt: 100 },
    { lemma: "newer-local", masteredAt: null, updatedAt: 200 },
    { lemma: "newer-remote", masteredAt: 50, updatedAt: 300 },
  ];
  const remote = [
    { lemma: "equal-remote-mastered", masteredAt: 100, updatedAt: 100 },
    { lemma: "equal-local-mastered", masteredAt: null, updatedAt: 100 },
    { lemma: "equal-both-null", masteredAt: null, updatedAt: 100 },
    { lemma: "newer-local", masteredAt: 10, updatedAt: 150 },
    { lemma: "newer-remote", masteredAt: null, updatedAt: 400 },
  ];

  const { merged } = mergeWordStatuses(local, remote);
  const byLemma = Object.fromEntries(merged.map((w) => [w.lemma, w.masteredAt]));

  assert.equal(byLemma["equal-remote-mastered"], 100, "remote mastered wins a tie");
  assert.equal(byLemma["equal-local-mastered"], 100, "local mastered is kept");
  assert.equal(byLemma["equal-both-null"], null);
  assert.equal(byLemma["newer-local"], null, "newer local wins");
  assert.equal(byLemma["newer-remote"], null, "newer remote wins, including un-mastering");
});

test("a newer remote tombstone removes the local live source", () => {
  const local = [entry("e1", 10, "still here")];
  const remote = [entry("e1", 20, "deleted on Android", 20)];
  const { merged, localChanged } = mergeVocabEntries(local, remote);
  assert.equal(merged.length, 1);
  assert.equal(merged[0].deletedAt, 20);
  assert.equal(localChanged, true, "the browser must apply the remote deletion");
});
