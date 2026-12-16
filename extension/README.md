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
| Selection detection + "Word" menu | ✅ |
| Word card overlay (shadow DOM) | ✅ |
| Star / unstar a source, mark mastered, remove one source | ✅ |
| Speak the word (`speechSynthesis`), delete the whole word | ✅ |
| 1–3 underline bars on collected words | ✅ |
| Local storage (IndexedDB) | ✅ |
| URL canonicalisation, paragraph anchors, `web\|…` locator | ✅ |
| Offline dictionary (ECDICT / Tatoeba) | ❌ P2 |
| WebDAV / S3 sync | ❌ P4 |
| Sense & example rendering in the card | ❌ P2 |
| Example-translation button | ❌ out of scope (needs the user's LLM key) |
| Stable-title cache (`webSourceTitles`) | ❌ P3 |

Until P2 lands, `resolveWord()` returns `null` for every word, so the "Word"
menu never appears. That is deliberate: without the dictionary we cannot tell a
real English word from a typo, and the native apps make the same call.

## Load it locally

```sh
# From the repository root
# 1. Open chrome://extensions
# 2. Enable "Developer mode"
# 3. "Load unpacked" → select this `extension/` directory
```

Reload the extension after editing any file under `src/`.

## Tests

The pure helpers (URL canonicalisation, locator encoding, word eligibility) are
covered by Node's built-in test runner. The scripts are plain classic scripts
that publish their exports on `self`, so the tests load them into a VM context
instead of relying on a bundler.

```sh
node --test extension/test/
```

## How it fits together

```
content script (per page)          service worker
├─ selection → "Word" menu   ───▶  ├─ IndexedDB (entries + words)
├─ context capture (UTF-16)        ├─ add / remove / mastered
├─ shadow-DOM word card     ◀───   └─ (P4: WebDAV / S3 sync)
└─ underline markers
```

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

## Known limitations

- **Markers scale with the font.** The 1–3 bars are drawn with `text-shadow`
  offsets proportional to the computed `font-size` so they stay inside the line
  box; pages with very tight `line-height` still need a visual pass in P5.
- **The context window is paragraph-scoped.** Offsets are measured inside the
  containing paragraph, then widened to the full sentence, so a word that also
  appears earlier on the page can no longer capture the wrong context.
- **Selections spanning two blocks offer no menu**, matching the native readers.
