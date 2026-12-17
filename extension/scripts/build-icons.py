#!/usr/bin/env python3
"""Generates the Chrome extension icons from the app's branding artwork.

Reusing `assets/branding/app_icon_source.png` keeps the toolbar icon identical
to the app icon: an open book with a red bookmark, which reads as "dictionary"
at 16px far better than a letter or a generic glyph.

Chrome asks for 16, 32, 48 and 128 px, and does not scale gracefully -- a
downscaled 128 looks muddy in the toolbar, so each size is resampled separately
from the 1024px source with a box filter.

Usage (from the repository root):
    python3 extension/scripts/build-icons.py
"""

from __future__ import annotations

import struct
import sys
import zlib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SOURCE = REPO_ROOT / "assets" / "branding" / "app_icon_source.png"
OUT_DIR = REPO_ROOT / "extension" / "icons"
SIZES = (16, 32, 48, 128)


def read_png(path: Path) -> tuple[int, int, list[bytes]]:
    """Decodes a truecolour PNG into (width, height, rows of RGBA bytes)."""
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path} is not a PNG")

    pos = 8
    width = height = bit_depth = colour_type = 0
    idat = bytearray()
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos : pos + 4])
        ctype = data[pos + 4 : pos + 8]
        chunk = data[pos + 8 : pos + 8 + length]
        if ctype == b"IHDR":
            width, height, bit_depth, colour_type = struct.unpack(">IIBB", chunk[:10])
        elif ctype == b"IDAT":
            idat += chunk
        elif ctype == b"IEND":
            break
        pos += 12 + length

    if bit_depth != 8 or colour_type not in (2, 6):
        raise ValueError("expected an 8-bit RGB or RGBA PNG")
    channels = 3 if colour_type == 2 else 4

    raw = zlib.decompress(bytes(idat))
    stride = width * channels
    rows: list[bytearray] = []
    prev = bytearray(stride)
    offset = 0
    for _ in range(height):
        filter_type = raw[offset]
        offset += 1
        line = bytearray(raw[offset : offset + stride])
        offset += stride
        # Undo the per-scanline filter (PNG spec, section 9).
        for i in range(stride):
            a = line[i - channels] if i >= channels else 0
            b = prev[i]
            c = prev[i - channels] if i >= channels else 0
            if filter_type == 1:
                line[i] = (line[i] + a) & 0xFF
            elif filter_type == 2:
                line[i] = (line[i] + b) & 0xFF
            elif filter_type == 3:
                line[i] = (line[i] + (a + b) // 2) & 0xFF
            elif filter_type == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pred = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                line[i] = (line[i] + pred) & 0xFF
        prev = line
        rows.append(line)

    if channels == 3:
        rows = [
            bytearray(b for x in range(width) for b in (r[x * 3], r[x * 3 + 1], r[x * 3 + 2], 255))
            for r in rows
        ]
    return width, height, rows


def write_png(path: Path, width: int, height: int, pixels: bytearray) -> None:
    def chunk(tag: bytes, payload: bytes) -> bytes:
        return (
            struct.pack(">I", len(payload))
            + tag
            + payload
            + struct.pack(">I", zlib.crc32(tag + payload) & 0xFFFFFFFF)
        )

    raw = bytearray()
    stride = width * 4
    for y in range(height):
        raw.append(0)  # filter: none
        raw += pixels[y * stride : (y + 1) * stride]

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    data = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + chunk(b"IEND", b"")
    )
    path.write_bytes(data)


def resize(src_w: int, src_h: int, rows: list[bytearray], size: int) -> bytearray:
    """Box-filter downsample, which averages every source pixel per target pixel."""
    out = bytearray(size * size * 4)
    scale_x = src_w / size
    scale_y = src_h / size
    for ty in range(size):
        y0 = int(ty * scale_y)
        y1 = max(y0 + 1, int((ty + 1) * scale_y))
        for tx in range(size):
            x0 = int(tx * scale_x)
            x1 = max(x0 + 1, int((tx + 1) * scale_x))
            r = g = b = a = 0
            count = 0
            for sy in range(y0, min(y1, src_h)):
                row = rows[sy]
                for sx in range(x0, min(x1, src_w)):
                    i = sx * 4
                    r += row[i]
                    g += row[i + 1]
                    b += row[i + 2]
                    a += row[i + 3]
                    count += 1
            o = (ty * size + tx) * 4
            out[o] = r // count
            out[o + 1] = g // count
            out[o + 2] = b // count
            out[o + 3] = a // count
    return out


def main() -> int:
    if not SOURCE.exists():
        print(f"error: missing {SOURCE}", file=sys.stderr)
        return 1

    width, height, rows = read_png(SOURCE)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for size in SIZES:
        pixels = resize(width, height, rows, size)
        target = OUT_DIR / f"icon{size}.png"
        write_png(target, size, size, pixels)
        print(f"wrote {target.relative_to(REPO_ROOT)} ({size}x{size})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
