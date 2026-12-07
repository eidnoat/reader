#!/usr/bin/env python3
"""Split LXGWWenKai.woff into frequency-ordered WOFF2 unicode-range subsets.

Outputs:
  - <out-dir>/lxgw-wenkai/*.woff2
  - <out-dir>/lxgw-wenkai.css

Preserves 100% of input cmap codepoints, OpenType layout features, and vertical metrics (vhea/vmtx).
Usage:
  uv run --with fonttools --with brotli python3 scripts/split-wenkai-font.py
"""

from __future__ import annotations

import argparse
import io
import shutil
from pathlib import Path
from typing import Iterable

from fontTools.subset import Options, Subsetter
from fontTools.ttLib import TTFont


def range_set(spans: Iterable[tuple[int, int]]) -> set[int]:
    out: set[int] = set()
    for start, end in spans:
        out.update(range(start, end + 1))
    return out


def gb2312_plane_codepoints(b1_start: int, b1_end: int) -> set[int]:
    out: set[int] = set()
    for b1 in range(b1_start, b1_end + 1):
        for b2 in range(0xA1, 0xFF):
            try:
                ch = bytes([b1, b2]).decode("gb2312")
            except UnicodeDecodeError:
                continue
            if len(ch) == 1:
                out.add(ord(ch))
    return out


def big5_level1_codepoints() -> set[int]:
    out: set[int] = set()
    b2_values = list(range(0x40, 0x7F)) + list(range(0xA1, 0xFF))
    for b1 in range(0xA4, 0xC7):
        for b2 in b2_values:
            try:
                ch = bytes([b1, b2]).decode("big5")
            except UnicodeDecodeError:
                continue
            if len(ch) == 1:
                out.add(ord(ch))
    return out


def format_unicode_range(codepoints: Iterable[int]) -> str:
    sorted_cps = sorted(set(codepoints))
    if not sorted_cps:
        return ""
    ranges: list[str] = []
    start = sorted_cps[0]
    prev = sorted_cps[0]
    for cp in sorted_cps[1:]:
        if cp == prev + 1:
            prev = cp
        else:
            ranges.append(fmt_span(start, prev))
            start = cp
            prev = cp
    ranges.append(fmt_span(start, prev))
    return ", ".join(ranges)


def fmt_span(start: int, end: int) -> str:
    if start == end:
        return f"U+{start:04X}"
    return f"U+{start:04X}-{end:04X}"


def build_buckets(all_cps: set[int], rest_chunk_size: int) -> list[tuple[str, list[int]]]:
    remaining = set(all_cps)
    buckets: list[tuple[str, list[int]]] = []

    def take(name: str, candidates: set[int]) -> None:
        selected = sorted(candidates & remaining)
        if selected:
            remaining.difference_update(selected)
            buckets.append((name, selected))

    latin_punct = range_set(
        [
            (0x0000, 0x024F),  # Basic Latin, Latin-1 Supplement, Latin Extended-A/B
            (0x1E00, 0x1EFF),  # Latin Extended Additional
            (0x2000, 0x206F),  # General Punctuation
            (0x20A0, 0x20CF),  # Currency Symbols
            (0x2100, 0x214F),  # Letterlike Symbols
            (0x2190, 0x22FF),  # Arrows & Mathematical Operators
            (0x3000, 0x303F),  # CJK Symbols and Punctuation
            (0xFE10, 0xFE1F),  # Vertical Forms
            (0xFE30, 0xFE6F),  # CJK Compatibility Forms & Small Form Variants
            (0xFF00, 0xFFEF),  # Halfwidth and Fullwidth Forms
        ]
    )
    take("wenkai-00-latin-punct.woff2", latin_punct)
    take("wenkai-01-gb1.woff2", gb2312_plane_codepoints(0xB0, 0xD7))
    take("wenkai-02-big5-extra.woff2", big5_level1_codepoints())
    take("wenkai-03-gb2.woff2", gb2312_plane_codepoints(0xD8, 0xF7))

    kana_sym = range_set(
        [
            (0x0370, 0x052F),  # Greek & Cyrillic
            (0x2070, 0x2FFF),  # Superscripts, Misc Symbols, Box Drawing, Shapes, Dingbats, CJK Radicals
            (0x3040, 0x33FF),  # Hiragana, Katakana, Bopomofo, Enclosed CJK, CJK Compatibility
            (0xFE00, 0xFEFF),  # Variation Selectors & Presentation Forms
        ]
    )
    take("wenkai-04-kana-sym.woff2", kana_sym)

    rest_sorted = sorted(remaining)
    idx = 5
    rest_part = 1
    for off in range(0, len(rest_sorted), rest_chunk_size):
        chunk = rest_sorted[off : off + rest_chunk_size]
        buckets.append((f"wenkai-{idx:02d}-rest-{rest_part:02d}.woff2", chunk))
        idx += 1
        rest_part += 1

    return buckets


def make_subset_options() -> Options:
    options = Options()
    options.flavor = "woff2"
    options.layout_features = ["*"]
    options.drop_tables = []
    options.notdef_outline = True
    options.hinting = True
    options.recalc_bounds = False
    options.recalc_timestamp = False
    return options


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--input",
        type=Path,
        default=Path("android/app/src/main/assets/reader_bridge/fonts/LXGWWenKai.woff"),
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=Path("android/app/src/main/assets/reader_bridge/fonts"),
    )
    parser.add_argument("--rest-chunk-size", type=int, default=2800)
    args = parser.parse_args()

    input_bytes = args.input.read_bytes()
    src_font = TTFont(io.BytesIO(input_bytes))
    src_tables = set(src_font.keys())
    has_vertical = "vhea" in src_tables and "vmtx" in src_tables
    all_cps = set(src_font.getBestCmap().keys())
    src_font.close()

    if not all_cps:
        raise RuntimeError(f"Input font has empty cmap: {args.input}")

    chunks_dir = args.out_dir / "lxgw-wenkai"
    if chunks_dir.exists():
        shutil.rmtree(chunks_dir)
    chunks_dir.mkdir(parents=True, exist_ok=True)

    buckets = build_buckets(all_cps, args.rest_chunk_size)
    css_rules: list[str] = []
    covered_cps: set[int] = set()
    total_bytes = 0
    fast_bytes = 0

    for filename, unicodes in buckets:
        font = TTFont(io.BytesIO(input_bytes))
        options = make_subset_options()
        subsetter = Subsetter(options=options)
        subsetter.populate(unicodes=unicodes)
        subsetter.subset(font)

        out_path = chunks_dir / filename
        font.save(out_path)
        font.close()

        # Re-open the generated WOFF2 to verify lossless cmap + vertical metrics tables.
        verify_font = TTFont(out_path)
        actual_cps = set(verify_font.getBestCmap().keys())
        verify_tables = set(verify_font.keys())
        verify_font.close()

        if has_vertical and not ({"vhea", "vmtx"} <= verify_tables):
            raise RuntimeError(f"Subset {filename} dropped vertical metrics tables vhea/vmtx")

        missing_from_bucket = set(unicodes) - actual_cps
        if missing_from_bucket:
            raise RuntimeError(
                f"Subset {filename} lost {len(missing_from_bucket)} codepoints"
            )

        covered_cps.update(actual_cps)
        size_bytes = out_path.stat().st_size
        total_bytes += size_bytes
        if filename in ("wenkai-00-latin-punct.woff2", "wenkai-01-gb1.woff2"):
            fast_bytes += size_bytes

        urange = format_unicode_range(actual_cps)
        css_rules.append(
            "@font-face {\n"
            "  font-family: 'LXGWWenKai';\n"
            f"  src: url('./lxgw-wenkai/{filename}') format('woff2');\n"
            "  font-weight: 400;\n"
            "  font-style: normal;\n"
            "  font-display: swap;\n"
            f"  unicode-range: {urange};\n"
            "}\n"
        )
        print(
            f"  {filename:30s} {len(actual_cps):6d} codepoints  {size_bytes / 1024:7.1f} KiB"
        )

    if covered_cps != all_cps:
        missing = len(all_cps - covered_cps)
        extra = len(covered_cps - all_cps)
        raise RuntimeError(
            f"Lossy cmap coverage! missing={missing}, extra={extra}"
        )

    css_path = args.out_dir / "lxgw-wenkai.css"
    css_path.write_text("\n".join(css_rules), encoding="utf-8")

    # Verify every CSS src target exists on disk.
    for filename, _ in buckets:
        assert (chunks_dir / filename).is_file(), f"Missing output chunk: {filename}"

    print(
        f"\nGenerated {len(buckets)} WOFF2 chunks covering {len(covered_cps)}/{len(all_cps)} codepoints."
    )
    print(f"First-paint fast subset (00 + 01): {fast_bytes / 1024:.1f} KiB")
    print(
        f"Total WOFF2 size: {total_bytes / (1024 * 1024):.2f} MiB (input WOFF: {len(input_bytes) / (1024 * 1024):.2f} MiB)"
    )


if __name__ == "__main__":
    main()
