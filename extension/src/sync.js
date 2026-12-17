/**
 * Remote-state merging, ported from `reader-sync`.
 *
 * Kept free of IndexedDB and `fetch` so the LWW rules can be unit-tested, and so
 * the browser and the native apps provably agree on what "merge" means. The
 * shapes match the Rust `RemoteState` / `RemoteVocabStatus`.
 */

/**
 * Last-writer-wins merge for vocabulary sources.
 *
 * Sources are keyed by `entryId` and compared on `updatedAt`. Soft-deleted rows
 * participate so a deletion propagates to other devices instead of being
 * resurrected by the next pull. Returns the merged list plus flags saying which
 * side changed, mirroring `merge_vocab_entries`.
 */
export function mergeVocabEntries(local, remote) {
  const byId = new Map();
  const localById = new Map(local.map((e) => [e.entryId, e]));
  const remoteById = new Map(remote.map((e) => [e.entryId, e]));

  let localChanged = false;
  let remoteChanged = false;

  for (const entry of local) byId.set(entry.entryId, entry);

  for (const incoming of remote) {
    const existing = localById.get(incoming.entryId);
    if (!existing) {
      byId.set(incoming.entryId, incoming);
      localChanged = true;
      continue;
    }
    const localAt = existing.updatedAt || 0;
    const remoteAt = incoming.updatedAt || 0;
    if (remoteAt > localAt) {
      byId.set(incoming.entryId, incoming);
      localChanged = true;
    } else if (remoteAt < localAt) {
      remoteChanged = true;
    }
  }

  for (const entry of local) {
    if (!remoteById.has(entry.entryId)) remoteChanged = true;
  }

  const merged = [...byId.values()].sort((a, b) =>
    a.entryId < b.entryId ? -1 : a.entryId > b.entryId ? 1 : 0,
  );
  return { merged, localChanged, remoteChanged };
}

/**
 * Last-writer-wins merge for word-level mastery, keyed by lemma.
 *
 * `masteredAt` is carried as-is (including `null`) so un-mastering on one device
 * propagates like mastering does.
 */
export function mergeWordStatuses(local, remote) {
  const byLemma = new Map();
  const localByLemma = new Map(local.map((w) => [w.lemma, w]));
  const remoteByLemma = new Map(remote.map((w) => [w.lemma, w]));

  let localChanged = false;
  let remoteChanged = false;

  for (const word of local) byLemma.set(word.lemma, word);

  for (const incoming of remote) {
    const existing = localByLemma.get(incoming.lemma);
    if (!existing) {
      byLemma.set(incoming.lemma, incoming);
      localChanged = true;
      continue;
    }
    const localAt = existing.updatedAt || 0;
    const remoteAt = incoming.updatedAt || 0;
    // Equal timestamps: a mastered state wins over a learning one, matching
    // `merge_vocab_word_statuses` in the core. Without this an identical
    // timestamp could leave the two devices disagreeing forever.
    const remoteMasteredWins =
      remoteAt === localAt &&
      (incoming.masteredAt || null) !== (existing.masteredAt || null) &&
      Boolean(incoming.masteredAt);
    if (remoteAt > localAt || remoteMasteredWins) {
      byLemma.set(incoming.lemma, incoming);
      localChanged = true;
    } else if (remoteAt < localAt) {
      remoteChanged = true;
    }
  }

  for (const word of local) {
    if (!remoteByLemma.has(word.lemma)) remoteChanged = true;
  }

  const merged = [...byLemma.values()].sort((a, b) =>
    a.lemma < b.lemma ? -1 : a.lemma > b.lemma ? 1 : 0,
  );
  return { merged, localChanged, remoteChanged };
}

/**
 * Remote `state.json` for one book, matching `RemoteState`.
 *
 * A book's `state.json` also holds its progress, notes, bookmarks and reading
 * preferences. Written from scratch it would wipe all of that, so the other
 * fields of the payload that was read are carried through and only
 * `vocabEntries` is replaced.
 */
export function buildRemoteState(entries, base = null) {
  const state =
    base && typeof base === "object" && !Array.isArray(base) ? { ...base } : {};
  state.vocabEntries = entries;
  return state;
}

/** Extracts the vocabulary sources from a remote `state.json` payload. */
export function readRemoteEntries(payload) {
  if (!payload || !Array.isArray(payload.vocabEntries)) return [];
  return payload.vocabEntries;
}

/** Remote `vocab_status.json`, matching `RemoteVocabStatus`. */
export function buildRemoteWordStatuses(words) {
  return { words };
}

export function readRemoteWordStatuses(payload) {
  if (!payload || !Array.isArray(payload.words)) return [];
  return payload.words;
}
