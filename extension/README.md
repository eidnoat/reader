# Reader Vocabulary — Chrome extension

Collect English words from any web page into the same vocabulary book the
Reader apps use. A site (`web:<host>`) acts as a virtual book, so the words you
collect on the web share mastery state and marker depth with the ones collected
while reading.

This is the **P1 scaffold**: selection menu, word card, local storage and page
markers all work, but the offline dictionary and remote sync are not wired up
yet. See "Status" below.

## Status

| Piece | State |
|---|---|
| Selection detection, card opens on selection | ✅ |
| Word card overlay (shadow DOM) | ✅ |
| Star / unstar a source, mark mastered, remove one source | ✅ |
| Speak the word (`speechSynthesis`), delete the whole word | ✅ |
| 1–3 underline bars on collected words | ✅ |
| Local storage (IndexedDB) | ✅ |
| URL canonicalisation, paragraph anchors, `web\|…` locator | ✅ |
| Offline dictionary (ECDICT / Tatoeba) | ✅ |
| Phonetic, grouped senses, examples in the card | ✅ |
| S3 sync (sources + mastery, LWW) | ✅ |
| WebDAV sync | ❌ unsupported by browser CORS (see below) |
| Stable-title cache | ✅ |
| Example-translation button | ❌ out of scope (needs the user's LLM key) |

Whether a selection is collectible is decided by the dictionary, exactly as in
the native apps: a valid word opens the card immediately, and anything that
cannot be resolved to a headword does nothing. There is no intermediate button --
selecting a word already states the intent.

## Load it locally

> `src/dict-data.js` is generated and git-ignored. Without it Chrome loads the
> extension with a broken dictionary and no word is ever collectible, so run the
> build step once after cloning or after pulling dictionary changes.

```sh
# From the repository root: generates src/dict-data.js from dict.sqlite,
# building dict.sqlite first if needed (~90 MB download, done once).
./extension/scripts/build.sh

# Then:
# 1. Open chrome://extensions
# 2. Enable "Developer mode"
# 3. "Load unpacked" → select this `extension/` directory
```

Reload the extension after editing any file under `src`; re-run `build.sh` after
changing the dictionary itself.

## Tests

The pure helpers (URL canonicalisation, locator encoding, word eligibility) are
covered by Node's built-in test runner. The scripts are plain classic scripts
that publish their exports on `globalThis`, so the tests load them into a VM
context instead of relying on a bundler.

```sh
node --test extension/test/*.test.cjs extension/test/*.test.mjs
```

`logic.test.cjs` needs `src/dict-data.js`, so run `build.sh` first.

`background.test.mjs` loads the real service worker with a stubbed `chrome` and
dispatches messages through it. That is how the settings page's `vocab:status`
crash was found: the handler returns a plain object, and the dispatcher used to
call `.then()` on it directly, so every settings load threw.

`lint.test.mjs` boots the content scripts in a VM over a DOM stub and fails on a
ReferenceError. That check exists because a refactor once dropped
`spansMultipleBlocks`/`rangeOfElement` while leaving their call sites behind,
which broke selection silently until someone loaded the extension.

## How it fits together

```
content script (per page)              service worker (one per profile)
├─ selection → "Word" menu   ───▶      ├─ dictionary index (5.5 MB, resident)
├─ context capture (UTF-16)            ├─ IndexedDB (entries + words + titles)
├─ shadow-DOM word card      ◀───      ├─ add / remove / mastered
└─ underline markers                   └─ S3 sync (SigV4)
```

The dictionary deliberately lives in the worker, not the content script. Putting
`dict-data.js` in `content_scripts` would have every tab parse its own copy of a
5.5 MB index and hold it resident; the worker keeps exactly one.

Two constraints shape this split, and both come from Chrome rather than from
the design:

- **Content scripts are bound by the host page's origin.** Even with
  `host_permissions`, a `fetch` from a content script is a cross-origin request
  against the page, so all networking must happen in the service worker.
- **Service workers have no DOM and are evicted when idle.** Nothing is cached
  in module scope; every handler re-opens IndexedDB, and the UI can only be
  drawn from the content script side.

## Locator format

Sources are stored in `vocab_entries.locator`, which the Rust core parses as
`web|<canonical_url>|<anchor>|<title>`:

| Segment | Meaning |
|---|---|
| `web` | fixed prefix, distinguishes browser sources from `range:` / `pdf:` |
| `canonical_url` | tracking params stripped, host lowercased, `www.` removed, no fragment |
| `anchor` | `p` + FNV-1a 32 of the containing paragraph, so reflows do not break it |
| `title` | `document.title`, `\|` escaped to `｜`, truncated to 200 chars |

The title lives in the locator (not in the book) because the book is the
*domain*: `Book.title` answers "which site", the locator answers "which
article". The core renders this as `《medium.com》· How I Learned Rust`.

Because the locator participates in the uniqueness constraint, the title must
never change for a given `(url, anchor)` — see `webSourceTitles` in the design
notes. P3 adds that cache; until then re-collecting after a page rename would
create a second source.

## Where the data lives

Collected words are stored in the extension's own IndexedDB
(`chrome-extension://<id>/`). That has one consequence worth knowing before it
surprises you:

| Action | Data |
|---|---|
| Click the extension's **Reload** button | **Kept** |
| Close / reopen the browser | **Kept** |
| **Remove** the extension, then **Load unpacked** | **Deleted** |

Removing an extension makes Chrome destroy everything under its origin, so a
remove/reload cycle starts from an empty book. This is Chrome's behaviour, not a
bug -- but it means a user who is not syncing has no copy anywhere.

Two ways to bridge that:

- **Sync** (S3): the durable answer, and the only one that spans devices.
- **Export / Import** in the settings page: writes a
  `reader-vocabulary-export` JSON file and merges it back on import. Importing
  a foreign file is rejected rather than treated as an empty book, so a wrong
  file can never look like data loss.

During development, prefer the **Reload** button for exactly this reason.

## Known limitations

- **Markers scale with the font.** The 1–3 bars are drawn with `text-shadow`
  offsets proportional to the computed `font-size` so they stay inside the line
  box; pages with very tight `line-height` still need a visual pass in P5.
- **The context window is paragraph-scoped.** Offsets are measured inside the
  containing paragraph, then widened to the full sentence, so a word that also
  appears earlier on the page can no longer capture the wrong context.
- **Selections spanning two blocks offer no menu**, matching the native readers.

## Dictionary index

The design originally called for shipping `dict.sqlite` and querying it with
sqlite-wasm. Two tables that only ever see primary-key lookups did not justify a
~1.5 MB wasm runtime plus a database handle inside a service worker Chrome
evicts after ~30 s idle, so `build-dict-index.py` emits a plain JSON index
instead (≈5.5 MB for 29k headwords and 30k forms).

Because nothing is compiled to wasm any more, the manifest no longer declares a
`content_security_policy` at all: Chrome's default (`script-src 'self'`) is
stricter than the `'wasm-unsafe-eval'` variant the plan would have needed.

`dictionary.js` is a faithful port of `reader-dict`:

1. an independent headword wins outright (`found`, `rose`, `left`, `saw`);
2. otherwise the reverse index picks the most frequent lemma, so `lives` →
   `life` rather than `live` because `life` ranks higher;
3. otherwise suffix heuristics, each candidate validated against the headword
   table.

Two consequences worth knowing:

- **`running` stays `running`**, not `run`, because ECDICT carries it as its own
  headword. This is the native behaviour and the tests pin it.
- **Trailing punctuation is trimmed**, so `run.` resolves to `run`.

## Site books and domains

A site book is one **registrable domain**, not one hostname. Every subdomain of
the same site shares a book:

| URL | Book |
|---|---|
| `en.wikipedia.org/wiki/X` | `wikipedia.org` |
| `zh.wikipedia.org/wiki/Y` | `wikipedia.org` |
| `blog.example.co.uk/p` | `example.co.uk` |
| `user.github.io/repo` | `user.github.io` |

Subdomains fold into their registrable domain so `en.`/`zh.`/`m.` editions of
one site do not become three separate books. Shared-hosting platforms
(`*.github.io`, `*.substack.com`, …) are the exception: each owner is its own
site, so the owner label is kept.

The suffix rules cover the ccTLD second levels people actually read on; a full
Public Suffix List is ~90 KB and would need weekly updates.

> **Existing data:** books created before this rule was fixed are keyed by the
> old host (for example `web:en.wikipedia.org`). They stay separate until those
> sources are re-collected, because changing the key would break the uniqueness
> constraint the native core enforces.

## When sync runs

| Trigger | Delay |
|---|---|
| Collect, remove or mark a word | 2 s debounce — three quick actions produce one pass |
| Import a backup | 2 s debounce |
| Browser start | immediately |
| Extension install or update | 2 s debounce |
| Alarm | every 15 minutes |
| Opening the vocabulary book | immediately, after the local list renders |
| The Sync button | immediately |

The alarm is why a word marked as mastered on a phone shows up without the
reader having to collect something first. `chrome.alarms` rather than
`setInterval`, because MV3 evicts an idle worker after ~30 s and takes any
pending timer with it, while an alarm wakes the worker back up. Fifteen minutes
is deliberate: this list does not need to be fresher, and every pass is a small
number of signed requests against the user's own bucket.

Opening the book syncs *after* rendering the local list, so a slow or
unreachable bucket never leaves the reader staring at an empty page.

## Sync

S3 only. Each site book round-trips as `books/<web:host>/state.json` and mastery
as `vocab_status.json`, both shaped exactly like the Rust `RemoteState` /
`RemoteVocabStatus`, so the apps and the browser merge the same way:

- sources are keyed by `entryId` with last-writer-wins on `updatedAt`;
- soft-deleted rows travel as tombstones so a deletion is not resurrected;
- mastery is keyed by lemma, with `masteredAt: null` propagating an un-master.

WebDAV is not implemented. Most servers do not answer the CORS preflight that
`PROPFIND` needs, so it cannot work from an extension origin; the settings page
says as much rather than offering a control that would fail at runtime.

Credentials live in `chrome.storage.local` (unencrypted, local to this browser
profile) and never leave the machine except as signed requests.

The bucket's CORS policy must allow `GET`, `PUT`, `DELETE` and `HEAD` from the
extension origin (`chrome-extension://<id>`), allow the headers
`authorization`, `x-amz-content-sha256`, `x-amz-date`, `content-type`,
`if-match` and `if-none-match`, and expose the `ETag` response header. Sync
uses the ETag for conditional writes so one device cannot overwrite a state
file changed concurrently on another device.
