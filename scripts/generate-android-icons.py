#!/usr/bin/env python3
"""Generate Android legacy mipmap PNG icons from assets/branding/app_icon_source.png (stdlib only)."""

from __future__ import annotations

import struct
import zlib
from pathlib import Path

DENSITIES = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}


def decode_rgba_png(path: Path) -> tuple[int, int, bytearray]:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path} is not a PNG")
    pos = 8
    w = h = bit_depth = color_type = 0
    idat = bytearray()
    while pos < len(data):
        length, ctype = struct.unpack(">I4s", data[pos : pos + 8])
        chunk = data[pos + 8 : pos + 8 + length]
        if ctype == b"IHDR":
            w, h, bit_depth, color_type = struct.unpack(">IIBB", chunk[:10])
            if bit_depth != 8 or color_type != 6:
                raise ValueError(f"Expected 8-bit RGBA PNG, got depth={bit_depth}, type={color_type}")
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break
        pos += 12 + length

    raw = zlib.decompress(bytes(idat))
    bpp = 4
    stride = w * bpp
    recon = bytearray(h * stride)
    for y in range(h):
        ft = raw[y * (stride + 1)]
        row = raw[y * (stride + 1) + 1 : (y + 1) * (stride + 1)]
        out_off = y * stride
        for x in range(stride):
            a = recon[out_off + x - bpp] if x >= bpp else 0
            b = recon[out_off - stride + x] if y > 0 else 0
            c = recon[out_off - stride + x - bpp] if (x >= bpp and y > 0) else 0
            v = row[x]
            if ft == 1:
                v = (v + a) & 255
            elif ft == 2:
                v = (v + b) & 255
            elif ft == 3:
                v = (v + ((a + b) >> 1)) & 255
            elif ft == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                v = (v + pr) & 255
            recon[out_off + x] = v
    return w, h, recon


def downscale_area_avg(w: int, h: int, rgba: bytearray, target: int) -> bytes:
    stride = w * 4
    out = bytearray()
    for dy in range(target):
        y0 = (dy * h) // target
        y1 = max(y0 + 1, ((dy + 1) * h) // target)
        out.append(0)  # filter type 0 (None)
        for dx in range(target):
            x0 = (dx * w) // target
            x1 = max(x0 + 1, ((dx + 1) * w) // target)
            count = (y1 - y0) * (x1 - x0)
            sr = sg = sb = sa = 0
            for sy in range(y0, y1):
                row_off = sy * stride
                for sx in range(x0, x1):
                    off = row_off + sx * 4
                    a = rgba[off + 3]
                    sr += rgba[off] * a
                    sg += rgba[off + 1] * a
                    sb += rgba[off + 2] * a
                    sa += a
            avg_a = sa // count
            if sa > 0:
                out.extend((sr // sa, sg // sa, sb // sa, avg_a))
            else:
                out.extend((0, 0, 0, 0))
    return bytes(out)


def encode_rgba_png(size: int, scanlines: bytes) -> bytes:
    def chunk(ctype: bytes, payload: bytes) -> bytes:
        crc = zlib.crc32(ctype + payload) & 0xFFFFFFFF
        return struct.pack(">I", len(payload)) + ctype + payload + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    idat = zlib.compress(scanlines, level=9)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    src = repo_root / "assets/branding/app_icon_source.png"
    res_dir = repo_root / "android/app/src/main/res"
    w, h, rgba = decode_rgba_png(src)
    for folder, size in DENSITIES.items():
        png_bytes = encode_rgba_png(size, downscale_area_avg(w, h, rgba, size))
        out_dir = res_dir / folder
        out_dir.mkdir(parents=True, exist_ok=True)
        for filename in ("ic_launcher.png", "ic_launcher_round.png"):
            (out_dir / filename).write_bytes(png_bytes)
        print(f"Generated {folder} ({size}x{size})")


if __name__ == "__main__":
    main()
