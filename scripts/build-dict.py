#!/usr/bin/env python3
"""Build the offline dictionary used by the vocabulary book feature.

Inputs (downloaded into a cache directory, or supplied with --ecdict / --tatoeba):

  * ECDICT CSV  — https://github.com/skywind3000/ECDICT
    Columns: word,phonetic,definition,translation,pos,collins,oxford,tag,bnc,frq,
             exchange,detail,audio
  * Tatoeba sentences (optional) — https://tatoeba.org downloads
    Used only to attach a couple of example sentences per common word.

Output: a read-only SQLite database with two tables.

  dict(word, phonetic, translation, pos_json, examples, rank)
  dict_form(form, lemma)            -- PRIMARY KEY (form, lemma)

Design rules encoded here (see tech-wordbook.md §2.1.2):

  1. Pure inflections (`ran`, `children`) are recorded in `dict_form` only.
     They must not appear in `dict` or lemmatization would return `ran`
     instead of `run`.
  2. Forms that are also independent headwords (`found`, `left`, `saw`,
     `rose`, `building`, `felt`) are kept in *both* tables. The Rust
     lemmatizer checks `dict` first, so these stay themselves.
  3. `dict_form` uses a composite primary key because one surface form can
     belong to several lemmas (`lives` -> life / live).
  4. `examples` may be empty. The UI hides the example block when absent.

Usage:
    python3 scripts/build-dict.py --out crates/reader-dict/assets/dict.sqlite
    python3 scripts/build-dict.py --ecdict /path/ecdict.csv --tatoeba /path/eng_sentences.tsv

Requires: Python 3.9+ (no third-party dependencies).
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import re
import sqlite3
import sys
import unicodedata
from pathlib import Path
from typing import Iterable, Iterator

# Words kept when --limit is applied. ECDICT's `frq` is a frequency rank where
# lower means more common; rows with frq == 0 have no ranking.
DEFAULT_LIMIT = 80_000

# Only the most common words get example sentences so the database stays small.
EXAMPLE_WORD_LIMIT = 30_000
MAX_EXAMPLES_PER_WORD = 2
MAX_EXAMPLE_CHARS = 90

POS_MARKERS = (
    "n.", "v.", "vt.", "vi.", "adj.", "adv.", "prep.", "conj.", "pron.",
    "num.", "art.", "aux.", "int.", "phr.",
)

# ECDICT's `pos` column uses bare codes such as "n/v/adj"; map them to markers
# so meanings without their own prefix still land in a sensible bucket.
POS_CODE_MAP = {
    "n": "n.",
    "v": "v.",
    "vt": "vt.",
    "vi": "vi.",
    "adj": "adj.",
    "adv": "adv.",
    "prep": "prep.",
    "conj": "conj.",
    "pron": "pron.",
    "num": "num.",
    "art": "art.",
    "aux": "aux.",
    "int": "int.",
    "phr": "phr.",
}

# ECDICT `exchange` segment letters:
#   p: past tense, d: past participle, i: -ing form, 3: third person singular,
#   r: comparative, t: superlative, s: plural, 0: lemma, 1: variant of
INFLECTION_SEGMENTS = ("p", "d", "i", "3", "r", "t", "s")


def log(message: str) -> None:
    print(message, file=sys.stderr)


def normalize(word: str) -> str:
    return unicodedata.normalize("NFKC", word).strip().lower()


def parse_exchange(value: str) -> dict[str, str]:
    """Parses `p:ran/d:run/i:running/0:run` into a dict."""
    out: dict[str, str] = {}
    if not value:
        return out
    for part in value.split("/"):
        if ":" not in part:
            continue
        key, _, val = part.partition(":")
        key = key.strip()
        if key:
            out[key] = val.strip()
    return out


def split_translation(translation: str, pos_hint: str = "") -> list[dict]:
    """Groups ECDICT's newline-separated translation into POS buckets.

    `pos_hint` is ECDICT's `pos` column (e.g. "n/v") and is applied to lines
    that carry no marker of their own.
    """
    default_pos = fallback_pos(pos_hint)
    groups: list[dict] = []
    for line in translation_lines(translation):
        pos = default_pos
        text = line
        for marker in POS_MARKERS:
            if line.startswith(marker):
                rest = line[len(marker):].strip()
                if rest:
                    pos, text = marker, rest
                break
        for group in groups:
            if group["pos"] == pos:
                group["meanings"].append(text)
                break
        else:
            groups.append({"pos": pos, "meanings": [text]})
    return groups


def fallback_pos(pos_hint: str) -> str:
    """First usable POS code from ECDICT's `pos` column, else a catch-all."""
    for code in re.split(r"[/,]", pos_hint or ""):
        mapped = POS_CODE_MAP.get(code.strip().lower())
        if mapped:
            return mapped
    return "other"


def iter_ecdict(path: Path) -> Iterator[dict]:
    with path.open("r", encoding="utf-8", newline="") as fh:
        reader = csv.DictReader(fh)
        for row in reader:
            word = (row.get("word") or "").strip()
            if not word:
                continue
            yield {
                "word": word,
                "phonetic": (row.get("phonetic") or "").strip() or None,
                "translation": (row.get("translation") or "").strip(),
                "exchange": (row.get("exchange") or "").strip(),
                "pos": (row.get("pos") or "").strip(),
                "frq": int(row.get("frq") or 0),
                "bnc": int(row.get("bnc") or 0),
            }


# Notes ECDICT writes for former-verbs whose row is only a lemma pointer.
# Notes ECDICT uses for former-verbs whose row is only a lemma pointer.
# `现在式` / `过去式` etc. must be covered: `is` reads
# "be的现在式第三人称", and missing that form would keep `is` as its own
# headword so collecting it never marks `was`.
INFLECTION_NOTE = re.compile(
    r"(的现在式|的过去式|的过去分词|的复数|的现在分词|的第三人称单数"
    r"|的比较级|的最高级|的原形|的变形"
    r"|past tense|past participle|plural of|present participle"
    r"|third-person singular|comparative of|superlative of|inflection of)",
    re.IGNORECASE,
)


def resolve_lemma(entry: dict, headword_set: set[str]) -> str | None:
    """Infers the lemma a row belongs to, or None when it stands alone.

    Two shapes occur in ECDICT:

    * explicit pointer — `exchange` contains `0:<lemma>` (`ran` -> `run`);
    * dangling inflection — no pointer, but the row is itself listed as a form
      of some other headword (`lives` is `s:lives` on `live`).

    Both are pure inflections and must be excluded from `dict`. Words with a
    real sense of their own are excluded only if they also keep a `dict` row
    (handled by the caller), which is why the ambiguity here is resolved by
    the pointer/residue checks in `is_pure_inflection`.
    """
    exchange = parse_exchange(entry["exchange"])
    if "0" in exchange:
        lemma = normalize(exchange["0"])
        return lemma if lemma and lemma != normalize(entry["word"]) else None
    return None


def has_independent_meaning(entry: dict, owners: list[str]) -> bool:
    """True when a row states a sense of its own.

    Rows like `lives` carry `translation = "life/live"` — a list of the lemmas
    it belongs to, not a meaning. Those are treated as having no meaning.
    """
    translation = entry["translation"].strip()
    if not translation:
        return False
    residue = translation
    for owner in owners:
        residue = residue.replace(owner, "")
    residue = re.sub(r"[\s,，、;；。:：/|\-—()（）\[\]【】]", "", residue)
    return residue != ""


# Parts of speech that mark a row as carrying its own lexical meaning. ECDICT
# writes `pl. 孩子` for plurals and bare `n. 赛跑` for gerunds; a headword with
# a real sense (found 建立, saw 锯子, rose 玫瑰) always uses these prefixes.
POS_QUALIFIERS = (
    "n.", "v.", "vt.", "vi.", "adj.", "a.", "adv.", "prep.", "conj.",
    "pron.", "num.", "art.", "aux.", "int.", "phr.", "abbr.",
)


def translation_lines(translation: str) -> list[str]:
    """Splits ECDICT's translation into lines.

    The CSV stores newlines as the two-character sequence `\n` in some rows and
    as real newlines in others, so both are handled.
    """
    return [line.strip() for line in translation.replace("\\n", "\n").splitlines() if line.strip()]


def starts_with_inflection_note(translation: str) -> bool:
    """True when the *first* line merely restates an inflection.

    `is` reads "be的现在式第三人称" before its technical senses, while `found`
    leads with its own meaning ("vt. 建立"). Rows like `is` must fold into
    `be`, or collecting `is` would never mark `was`.
    """
    lines = translation_lines(translation)
    return bool(lines) and bool(INFLECTION_NOTE.search(lines[0]))


def has_pos_qualified_sense(translation: str) -> bool:
    """True when a row states a meaning with a part-of-speech prefix.

    Rows that only restate an inflection (`child的复数`, `pl. 孩子`) or that are
    bare lemma lists (`life/live`) do not qualify.
    """
    for line in translation_lines(translation):
        if INFLECTION_NOTE.search(line):
            continue
        lowered = line.lower()
        if lowered.startswith("pl.") or lowered.startswith("复数"):
            continue
        if any(lowered.startswith(q) for q in POS_QUALIFIERS):
            return True
        # A line with no prefix at all is still a meaning (e.g. "海牙").
        if not lowered.startswith("["):
            return True
    return False


def is_pure_inflection(entry: dict) -> bool:
    """True when the row carries only a lemma pointer and no real meaning.

    ECDICT ships `ran`, `gone`, `children` as headwords whose translation is
    empty or merely "run的过去式". Those must live in `dict_form` only, or the
    lemmatizer would return `ran` instead of `run`.

    Forms that also carry a genuine sense (`found` 建立, `left` 左边, `rose`
    玫瑰) keep their own row and therefore stay independent — the Rust
    lemmatizer checks `dict` first for exactly that reason.
    """
    exchange = parse_exchange(entry["exchange"])
    if "0" not in exchange:
        return False
    translation = entry["translation"].strip()
    if not translation:
        return True

    # `children` carries `pl. 孩子` and `running` carries `n. 赛跑`, yet both must
    # fold into `child` / `run`: their meanings are the same lexical unit as the
    # lemma. `found` (建立), `saw` (锯子) and `rose` (玫瑰) state an unrelated
    # sense and keep their own entry. A part-of-speech prefix is what separates
    # the two, so treat a row as pure inflection unless it qualifies.
    #
    # A leading inflection note wins over later technical senses: `is` reads
    # "be的现在式第三人称" before listing computing terms, and must still fold
    # into `be` so that collecting it marks `was`.
    if starts_with_inflection_note(translation):
        return True
    return not has_pos_qualified_sense(translation)


def iter_tatoeba(path: Path) -> Iterator[tuple[str, str]]:
    """Yields (sentence, language) from a Tatoeba `sentences.tsv` export."""
    with path.open("r", encoding="utf-8", newline="") as fh:
        for line in fh:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3:
                continue
            sentence, lang = parts[2], parts[1]
            yield sentence, lang


def build_examples(sentences: Iterable[tuple[str, str]], wanted: set[str]) -> dict[str, list[dict]]:
    """Attaches up to MAX_EXAMPLES_PER_WORD short sentences to each word."""
    token_re = re.compile(r"[A-Za-z]+(?:['\u2019\-][A-Za-z]+)*")
    examples: dict[str, list[dict]] = {}
    for sentence, lang in sentences:
        if lang != "eng":
            continue
        if len(sentence) > MAX_EXAMPLE_CHARS:
            continue
        seen: set[str] = set()
        for token in token_re.findall(sentence):
            key = token.lower()
            if key not in wanted or key in seen:
                continue
            seen.add(key)
            bucket = examples.setdefault(key, [])
            if len(bucket) >= MAX_EXAMPLES_PER_WORD:
                continue
            if any(item["en"] == sentence for item in bucket):
                continue
            bucket.append({"en": sentence})
    return examples


def ensure_schema(conn: sqlite3.Connection) -> None:
    conn.executescript(
        """
        DROP TABLE IF EXISTS dict;
        DROP TABLE IF EXISTS dict_form;
        CREATE TABLE dict (
            word        TEXT PRIMARY KEY NOT NULL,
            phonetic    TEXT,
            translation TEXT NOT NULL,
            pos_json    TEXT,
            examples    TEXT,
            rank        INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE dict_form (
            form  TEXT NOT NULL,
            lemma TEXT NOT NULL,
            PRIMARY KEY (form, lemma)
        );
        CREATE INDEX idx_dict_form_lemma ON dict_form(lemma);
        """
    )


def build(args: argparse.Namespace) -> int:
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.exists():
        out.unlink()

    log(f"reading ECDICT from {args.ecdict}")
    entries = [e for e in iter_ecdict(Path(args.ecdict))]
    log(f"  {len(entries)} raw rows")

    # Keep ranked common words first; entries with frq == 0 sort last.
    entries.sort(key=lambda e: (e["frq"] == 0, e["frq"] or e["bnc"] or 10**9))
    if args.limit and len(entries) > args.limit:
        entries = entries[: args.limit]
        log(f"  trimmed to {len(entries)} words (--limit)")

    # Build the global form -> lemma relation first so dangling inflections
    # (rows with no `0:` pointer that some other row lists as its form) can be
    # detected before deciding what belongs in `dict`.
    raw_words = {normalize(e["word"]) for e in entries}
    form_owner: dict[str, list[str]] = {}
    for entry in entries:
        owner = normalize(entry["word"])
        exchange = parse_exchange(entry["exchange"])
        for segment in INFLECTION_SEGMENTS:
            form = exchange.get(segment)
            if form:
                form_owner.setdefault(normalize(form), []).append(owner)

    headwords: dict[str, dict] = {}
    pure_inflections: dict[str, str] = {}
    for entry in entries:
        word = normalize(entry["word"])
        if not word or not re.fullmatch(r"[a-z][a-z'\-]*", word):
            continue

        lemma = resolve_lemma(entry, raw_words)
        if lemma is not None and is_pure_inflection(entry):
            pure_inflections[word] = lemma
            continue

        # Dangling inflection: listed as a form of one or more other words,
        # has no pointer of its own, and no independent translation. Ambiguous
        # ownership (`lives` -> life / live) still resolves through dict_form,
        # which keeps every (form, lemma) pair.
        if lemma is None:
            owners = [o for o in form_owner.get(word, []) if o != word]
            if owners and not has_pos_qualified_sense(entry["translation"]):
                pure_inflections[word] = owners[0]
                continue

        if word not in headwords:
            headwords[word] = entry

    log(f"  {len(headwords)} headwords, {len(pure_inflections)} pure inflections")

    forms: dict[tuple[str, str], None] = {}
    for word, entry in headwords.items():
        exchange = parse_exchange(entry["exchange"])
        for segment in INFLECTION_SEGMENTS:
            form = exchange.get(segment)
            if not form:
                continue
            form = normalize(form)
            if form and form != word:
                forms[(form, word)] = None
    for form, lemma in pure_inflections.items():
        if lemma in headwords:
            forms[(form, lemma)] = None

    examples: dict[str, list[dict]] = {}
    if args.tatoeba:
        wanted = {
            word
            for word, entry in headwords.items()
            if entry["frq"] and entry["frq"] <= EXAMPLE_WORD_LIMIT
        }
        log(f"reading Tatoeba examples from {args.tatoeba} for {len(wanted)} words")
        examples = build_examples(iter_tatoeba(Path(args.tatoeba)), wanted)
        log(f"  attached examples to {len(examples)} words")

    conn = sqlite3.connect(out)
    try:
        ensure_schema(conn)
        conn.executemany(
            "INSERT OR REPLACE INTO dict(word, phonetic, translation, pos_json, examples, rank)"
            " VALUES (?, ?, ?, ?, ?, ?)",
            (
                (
                    word,
                    entry["phonetic"],
                    entry["translation"],
                    json.dumps(
                        split_translation(entry["translation"], entry.get("pos", "")),
                        ensure_ascii=False,
                    ),
                    json.dumps(examples[word], ensure_ascii=False) if word in examples else None,
                    entry["frq"] or entry["bnc"] or 10**9,
                )
                for word, entry in headwords.items()
            ),
        )
        conn.executemany(
            "INSERT OR IGNORE INTO dict_form(form, lemma) VALUES (?, ?)",
            forms.keys(),
        )
        conn.commit()
        conn.execute("VACUUM")
    finally:
        conn.close()

    digest = hashlib.sha256(out.read_bytes()).hexdigest()
    size_mb = out.stat().st_size / (1024 * 1024)
    meta = {
        "ecdict": str(args.ecdict),
        "tatoeba": str(args.tatoeba) if args.tatoeba else None,
        "words": len(headwords),
        "forms": len(forms),
        "examples": len(examples),
        "sha256": digest,
        "size_mb": round(size_mb, 2),
    }
    meta_path = out.with_suffix(out.suffix + ".json")
    meta_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
    log(f"wrote {out} ({size_mb:.1f} MB, sha256={digest[:16]}…)")
    log(f"wrote {meta_path}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ecdict", required=True, help="Path to ECDICT's stardict.csv")
    parser.add_argument("--tatoeba", help="Optional Tatoeba sentences.tsv for example sentences")
    parser.add_argument(
        "--out",
        default="crates/reader-dict/assets/dict.sqlite",
        help="Output SQLite database path",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=DEFAULT_LIMIT,
        help=f"Maximum number of headwords to keep (default {DEFAULT_LIMIT})",
    )
    return build(parser.parse_args(argv))


if __name__ == "__main__":
    raise SystemExit(main())
