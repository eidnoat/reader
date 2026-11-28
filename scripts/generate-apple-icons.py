#!/usr/bin/env python3
"""Generate iOS (Light, Dark, Tinted) and macOS AppIcon.appiconset PNGs from assets/branding/app_icon_source.png."""

from __future__ import annotations

from collections import deque
import json
import math
import struct
import zlib
from pathlib import Path

DARK_BG_RGB = (30, 30, 30)  # #1E1E1E matching ReaderDarkColorScheme.surfaceContainer

MACOS_SLOTS = [
    ("16x16", "1x", 16),
    ("16x16", "2x", 32),
    ("32x32", "1x", 32),
    ("32x32", "2x", 64),
    ("128x128", "1x", 128),
    ("128x128", "2x", 256),
    ("256x256", "1x", 256),
    ("256x256", "2x", 512),
    ("512x512", "1x", 512),
    ("512x512", "2x", 1024),
]


def read_png_rgba(path: Path) -> tuple[int, int, bytes]:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path} is not a PNG")
    pos = 8
    idat = bytearray()
    w = h = bd = ct = 0
    while pos < len(data):
        ln, typ = struct.unpack(">I4s", data[pos : pos + 8])
        chunk = data[pos + 8 : pos + 8 + ln]
        pos += 12 + ln
        if typ == b"IHDR":
            w, h, bd, ct = struct.unpack(">IIBB", chunk[:10])
        elif typ == b"IDAT":
            idat.extend(chunk)
        elif typ == b"IEND":
            break
    if bd != 8 or ct not in (2, 6):
        raise ValueError(f"Expected 8-bit RGB/RGBA PNG, got bd={bd}, ct={ct}")
    raw = zlib.decompress(bytes(idat))
    bpp = 4 if ct == 6 else 3
    stride = w * bpp
    recon = bytearray(h * stride)

    def paeth(a: int, b: int, c: int) -> int:
        p = a + b - c
        pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
        return a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)

    i = 0
    for y in range(h):
        ft = raw[i]
        i += 1
        row = y * stride
        for x in range(stride):
            v = raw[i]
            i += 1
            a = recon[row + x - bpp] if x >= bpp else 0
            b = recon[row - stride + x] if y > 0 else 0
            c = recon[row - stride + x - bpp] if (y > 0 and x >= bpp) else 0
            if ft == 0:
                val = v
            elif ft == 1:
                val = (v + a) & 0xFF
            elif ft == 2:
                val = (v + b) & 0xFF
            elif ft == 3:
                val = (v + ((a + b) >> 1)) & 0xFF
            elif ft == 4:
                val = (v + paeth(a, b, c)) & 0xFF
            else:
                raise ValueError(f"Unsupported PNG filter {ft}")
            recon[row + x] = val

    if ct == 6:
        return w, h, bytes(recon)

    rgba = bytearray(w * h * 4)
    for idx in range(w * h):
        rgba[idx * 4] = recon[idx * 3]
        rgba[idx * 4 + 1] = recon[idx * 3 + 1]
        rgba[idx * 4 + 2] = recon[idx * 3 + 2]
        rgba[idx * 4 + 3] = 255
    return w, h, bytes(rgba)


def write_png_rgba(path: Path, w: int, h: int, px: bytes | bytearray) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    stride = w * 4
    raw = bytearray((stride + 1) * h)
    for y in range(h):
        dst_row = y * (stride + 1)
        src_row = y * stride
        raw[dst_row] = 0
        raw[dst_row + 1 : dst_row + 1 + stride] = px[src_row : src_row + stride]

    def chunk(tag: bytes, payload: bytes) -> bytes:
        crc = zlib.crc32(tag + payload) & 0xFFFFFFFF
        return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + chunk(b"IEND", b"")
    )
    path.write_bytes(png)


def extract_foreground(w: int, h: int, src_px: bytes) -> bytes:
    """Flood-fill exterior white card pixels and unblend the anti-aliased fringe."""
    def is_exterior_white(idx: int) -> bool:
        o = idx * 4
        r, g, b, a = src_px[o], src_px[o + 1], src_px[o + 2], src_px[o + 3]
        return a < 10 or (r >= 253 and g >= 253 and b >= 253)

    bg_mask = bytearray(w * h)
    q = deque()
    for x in range(w):
        for y in (0, h - 1):
            idx = y * w + x
            if not bg_mask[idx] and is_exterior_white(idx):
                bg_mask[idx] = 1
                q.append((x, y))
    for y in range(h):
        for x in (0, w - 1):
            idx = y * w + x
            if not bg_mask[idx] and is_exterior_white(idx):
                bg_mask[idx] = 1
                q.append((x, y))

    while q:
        x, y = q.popleft()
        for nx, ny in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
            if 0 <= nx < w and 0 <= ny < h:
                idx = ny * w + nx
                if not bg_mask[idx] and is_exterior_white(idx):
                    bg_mask[idx] = 1
                    q.append((nx, ny))

    fg_px = bytearray(src_px)
    for idx in range(w * h):
        if bg_mask[idx]:
            o = idx * 4
            fg_px[o : o + 4] = b"\x00\x00\x00\x00"

    dist = bytearray(w * h)
    ring = []
    for y in range(h):
        for x in range(w):
            idx = y * w + x
            if bg_mask[idx]:
                continue
            for nx, ny in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
                if 0 <= nx < w and 0 <= ny < h and bg_mask[ny * w + nx]:
                    dist[idx] = 1
                    ring.append((x, y, idx))
                    break
    ring2 = []
    for x, y, _ in ring:
        for nx, ny in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
            if 0 <= nx < w and 0 <= ny < h:
                idx = ny * w + nx
                if not bg_mask[idx] and dist[idx] == 0:
                    dist[idx] = 2
                    ring2.append((nx, ny, idx))

    candidates = (
        (126.0, 82.0, 56.0),
        (196.0, 86.0, 61.0),
    )
    for _, _, idx in ring + ring2:
        o = idx * 4
        r, g, b = float(src_px[o]), float(src_px[o + 1]), float(src_px[o + 2])
        best = None
        for c_fg in candidates:
            dx, dy, dz = c_fg[0] - 255.0, c_fg[1] - 255.0, c_fg[2] - 255.0
            denom = dx * dx + dy * dy + dz * dz
            t = max(0.0, min(1.0, ((r - 255.0) * dx + (g - 255.0) * dy + (b - 255.0) * dz) / denom))
            pr, pg, pb = 255.0 + t * dx, 255.0 + t * dy, 255.0 + t * dz
            err = math.sqrt((r - pr) ** 2 + (g - pg) ** 2 + (b - pb) ** 2)
            if best is None or err < best[2]:
                best = (c_fg, t, err)
        c_fg, t, err = best
        if err <= 18.0:
            fg_px[o] = int(round(c_fg[0]))
            fg_px[o + 1] = int(round(c_fg[1]))
            fg_px[o + 2] = int(round(c_fg[2]))
            fg_px[o + 3] = int(round(255.0 * t))

    return bytes(fg_px)


def to_premul_rows(w: int, h: int, px: bytes) -> list[list[float]]:
    rows = []
    for y in range(h):
        row = [0.0] * (w * 4)
        base = y * w * 4
        for x in range(w):
            o = base + x * 4
            a = float(px[o + 3])
            af = a / 255.0
            idx = x * 4
            row[idx] = px[o] * af
            row[idx + 1] = px[o + 1] * af
            row[idx + 2] = px[o + 2] * af
            row[idx + 3] = a
        rows.append(row)
    return rows


def axis_weights(src_n: int, dst_n: int):
    spans = []
    for ox in range(dst_n):
        s0 = ox * src_n / dst_n
        s1 = (ox + 1) * src_n / dst_n
        tw = s1 - s0
        x0 = math.floor(s0)
        x1 = min(src_n - 1, math.ceil(s1) - 1)
        items = []
        for sx in range(x0, x1 + 1):
            ov = min(sx + 1, s1) - max(sx, s0)
            if ov > 0:
                items.append((sx, ov / tw))
        spans.append(items)
    return spans


def downsample_premul(src_w: int, src_h: int, premul_rows: list[list[float]], dst_n: int) -> bytearray:
    xw = axis_weights(src_w, dst_n)
    yw = axis_weights(src_h, dst_n)

    horiz = []
    for sy in range(src_h):
        sr = premul_rows[sy]
        hr = [0.0] * (dst_n * 4)
        for ox, weights in enumerate(xw):
            r = g = b = a = 0.0
            for sx, wt in weights:
                idx = sx * 4
                r += sr[idx] * wt
                g += sr[idx + 1] * wt
                b += sr[idx + 2] * wt
                a += sr[idx + 3] * wt
            oidx = ox * 4
            hr[oidx] = r
            hr[oidx + 1] = g
            hr[oidx + 2] = b
            hr[oidx + 3] = a
        horiz.append(hr)

    out = bytearray(dst_n * dst_n * 4)
    for oy, weights in enumerate(yw):
        orow = oy * dst_n * 4
        for ox in range(dst_n):
            col_off = ox * 4
            r = g = b = a = 0.0
            for sy, wt in weights:
                hr = horiz[sy]
                r += hr[col_off] * wt
                g += hr[col_off + 1] * wt
                b += hr[col_off + 2] * wt
                a += hr[col_off + 3] * wt
            oidx = orow + col_off
            ai = int(round(max(0.0, min(255.0, a))))
            if ai == 0:
                continue
            af = a / 255.0
            out[oidx] = int(round(max(0.0, min(255.0, r / af))))
            out[oidx + 1] = int(round(max(0.0, min(255.0, g / af))))
            out[oidx + 2] = int(round(max(0.0, min(255.0, b / af))))
            out[oidx + 3] = ai
    return out


def composite_opaque_square(size: int, fg_px: bytearray, bg_rgb: tuple[int, int, int], tinted: bool = False) -> bytearray:
    out = bytearray(size * size * 4)
    br, bg_c, bb = bg_rgb
    for i in range(size * size):
        o = i * 4
        fa = fg_px[o + 3] / 255.0
        inv = 1.0 - fa
        r, g, b = fg_px[o], fg_px[o + 1], fg_px[o + 2]
        if tinted:
            lum = 0.299 * r + 0.587 * g + 0.114 * b
            # Lift dark brown outlines slightly against black background for iOS tinted home screen clarity
            v = min(255.0, lum * 1.12 + 30.0)
            r = g = b = v
        out[o] = int(round(r * fa + br * inv))
        out[o + 1] = int(round(g * fa + bg_c * inv))
        out[o + 2] = int(round(b * fa + bb * inv))
        out[o + 3] = 255
    return out


def build_macos_squircle_icon(size: int, fg_rows: list[list[float]], src_w: int, src_h: int) -> bytearray:
    """Render macOS HIG icon with transparent gutter and subtle shadow around rounded squircle."""
    card_ratio = 824.0 / 1024.0
    card_radius_ratio = 185.4 / 1024.0
    fg_inner = max(8, int(round(size * card_ratio * 0.90)))
    fg_scaled = downsample_premul(src_w, src_h, fg_rows, fg_inner)

    out = bytearray(size * size * 4)
    half_extent = size * card_ratio * 0.5
    radius = size * card_radius_ratio
    center = size * 0.5
    ox0 = (size - fg_inner) // 2
    oy0 = (size - fg_inner) // 2

    for y in range(size):
        py = (y + 0.5) - center
        for x in range(size):
            px = (x + 0.5) - center
            qx = abs(px) - (half_extent - radius)
            qy = abs(py) - (half_extent - radius)
            sd = math.hypot(max(qx, 0.0), max(qy, 0.0)) + min(max(qx, qy), 0.0) - radius
            cov = max(0.0, min(1.0, 0.75 - sd))
            if cov <= 0.0:
                continue
            r = g = b = 255.0
            # Subtle hairline border at the very edge for light wallpapers
            if sd > -max(1.0, size / 512.0):
                r = g = b = 228.0
            ix = x - ox0
            iy = y - oy0
            if 0 <= ix < fg_inner and 0 <= iy < fg_inner:
                si = (iy * fg_inner + ix) * 4
                fa = fg_scaled[si + 3] / 255.0
                if fa > 0.0:
                    inv = 1.0 - fa
                    r = fg_scaled[si] * fa + r * inv
                    g = fg_scaled[si + 1] * fa + g * inv
                    b = fg_scaled[si + 2] * fa + b * inv
            oi = (y * size + x) * 4
            out[oi] = int(round(max(0.0, min(255.0, r))))
            out[oi + 1] = int(round(max(0.0, min(255.0, g))))
            out[oi + 2] = int(round(max(0.0, min(255.0, b))))
            out[oi + 3] = int(round(max(0.0, min(255.0, 255.0 * cov))))
    return out


def blit_centered(size: int, inner_size: int, inner_px: bytearray) -> bytearray:
    out = bytearray(size * size * 4)
    ox0 = (size - inner_size) // 2
    oy0 = (size - inner_size) // 2
    row_bytes = inner_size * 4
    for y in range(inner_size):
        src_off = y * row_bytes
        dst_off = ((oy0 + y) * size + ox0) * 4
        out[dst_off : dst_off + row_bytes] = inner_px[src_off : src_off + row_bytes]
    return out


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    src_path = repo_root / "assets/branding/app_icon_source.png"
    xcassets = repo_root / "apple/Shared/Assets.xcassets"
    iconset = xcassets / "AppIcon.appiconset"
    iconset.mkdir(parents=True, exist_ok=True)

    w, h, src_px = read_png_rgba(src_path)
    fg_px = extract_foreground(w, h, src_px)
    fg_rows = to_premul_rows(w, h, fg_px)

    # iOS 1024x1024 (opaque Light / Dark / Tinted)
    ios_inner = 920
    ios_fg = blit_centered(1024, ios_inner, downsample_premul(w, h, fg_rows, ios_inner))
    write_png_rgba(iconset / "icon-ios-1024.png", 1024, 1024, composite_opaque_square(1024, ios_fg, (255, 255, 255)))
    write_png_rgba(iconset / "icon-ios-dark-1024.png", 1024, 1024, composite_opaque_square(1024, ios_fg, DARK_BG_RGB))
    write_png_rgba(iconset / "icon-ios-tinted-1024.png", 1024, 1024, composite_opaque_square(1024, ios_fg, (0, 0, 0), tinted=True))

    images = [
        {
            "filename": "icon-ios-1024.png",
            "idiom": "universal",
            "platform": "ios",
            "size": "1024x1024",
        },
        {
            "appearances": [{"appearance": "luminosity", "value": "dark"}],
            "filename": "icon-ios-dark-1024.png",
            "idiom": "universal",
            "platform": "ios",
            "size": "1024x1024",
        },
        {
            "appearances": [{"appearance": "luminosity", "value": "tinted"}],
            "filename": "icon-ios-tinted-1024.png",
            "idiom": "universal",
            "platform": "ios",
            "size": "1024x1024",
        },
    ]

    rendered_mac: dict[int, bytearray] = {}
    for size_lbl, scale_lbl, px_size in MACOS_SLOTS:
        if px_size not in rendered_mac:
            rendered_mac[px_size] = build_macos_squircle_icon(px_size, fg_rows, w, h)
        fname = f"icon-mac-{size_lbl}-{scale_lbl}.png"
        write_png_rgba(iconset / fname, px_size, px_size, rendered_mac[px_size])
        images.append(
            {
                "filename": fname,
                "idiom": "mac",
                "scale": scale_lbl,
                "size": size_lbl,
            }
        )

    (xcassets / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )
    (iconset / "Contents.json").write_text(
        json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"Generated Apple AppIcon.appiconset ({len(images)} slots) in {iconset}")


if __name__ == "__main__":
    main()
