#!/usr/bin/env python3
"""Generate Android adaptive, legacy mipmap, and splash PNG icons from assets/branding/app_icon_source.png (stdlib only)."""

from __future__ import annotations

from collections import deque
import math
import shutil
import struct
import zlib
from pathlib import Path

LEGACY_DENSITIES = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}

ADAPTIVE_FOREGROUNDS = {
    "mipmap-mdpi": 108,
    "mipmap-hdpi": 162,
    "mipmap-xhdpi": 216,
    "mipmap-xxhdpi": 324,
    "mipmap-xxxhdpi": 432,
}

SPLASH_LOGO_SIZE = 512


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
            if bit_depth != 8 or color_type not in (2, 6):
                raise ValueError(f"Expected 8-bit RGB/RGBA PNG, got depth={bit_depth}, type={color_type}")
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break
        pos += 12 + length

    raw = zlib.decompress(bytes(idat))
    bpp = 4 if color_type == 6 else 3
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

    if color_type == 6:
        return w, h, recon

    rgba = bytearray(w * h * 4)
    for i in range(w * h):
        rgba[i * 4] = recon[i * 3]
        rgba[i * 4 + 1] = recon[i * 3 + 1]
        rgba[i * 4 + 2] = recon[i * 3 + 2]
        rgba[i * 4 + 3] = 255
    return w, h, rgba


def sample_box_premultiplied(
    src_w: int,
    src_h: int,
    rgba: bytearray,
    sx0: float,
    sy0: float,
    sx1: float,
    sy1: float,
) -> tuple[float, float, float, float]:
    """Exact fractional area average in premultiplied RGBA space inside [sx0, sx1) x [sy0, sy1)."""
    box_area = (sx1 - sx0) * (sy1 - sy0)
    if box_area <= 0.0:
        return (0.0, 0.0, 0.0, 0.0)

    cx0 = max(0.0, sx0)
    cy0 = max(0.0, sy0)
    cx1 = min(float(src_w), sx1)
    cy1 = min(float(src_h), sy1)
    if cx1 <= cx0 or cy1 <= cy0:
        return (0.0, 0.0, 0.0, 0.0)

    ix0 = max(0, int(math.floor(cx0)))
    ix1 = min(src_w - 1, int(math.ceil(cx1)) - 1)
    iy0 = max(0, int(math.floor(cy0)))
    iy1 = min(src_h - 1, int(math.ceil(cy1)) - 1)

    stride = src_w * 4
    pr = pg = pb = pa = 0.0
    for sy in range(iy0, iy1 + 1):
        wy = min(cy1, float(sy + 1)) - max(cy0, float(sy))
        if wy <= 0.0:
            continue
        row_off = sy * stride
        for sx in range(ix0, ix1 + 1):
            wx = min(cx1, float(sx + 1)) - max(cx0, float(sx))
            if wx <= 0.0:
                continue
            off = row_off + sx * 4
            a = rgba[off + 3]
            if a == 0:
                continue
            w = wx * wy
            aw = a * w
            pr += rgba[off] * aw
            pg += rgba[off + 1] * aw
            pb += rgba[off + 2] * aw
            pa += aw

    # Return mean premultiplied R/G/B in [0..255] (normalized by pixel alpha 255) and mean alpha in [0..255]
    inv_norm = 1.0 / (box_area * 255.0)
    return (pr * inv_norm, pg * inv_norm, pb * inv_norm, pa / box_area)


def sdf_rounded_rect(px: float, py: float, half_extent: float, corner_radius: float) -> float:
    qx = abs(px) - (half_extent - corner_radius)
    qy = abs(py) - (half_extent - corner_radius)
    return math.hypot(max(qx, 0.0), max(qy, 0.0)) + min(max(qx, qy), 0.0) - corner_radius


def render_centered_icon(
    src_w: int,
    src_h: int,
    rgba: bytearray,
    out_size: int,
    scale: float,
    bg_shape: str | None = None,
) -> bytes:
    """Render source centered at `scale`, optionally composited over an anti-aliased white rounded-rect or circle."""
    scaled_w = out_size * scale
    scaled_h = out_size * scale
    offset = (out_size - scaled_w) * 0.5
    inv_scale_x = src_w / scaled_w
    inv_scale_y = src_h / scaled_h
    center = out_size * 0.5
    out = bytearray()

    for dy in range(out_size):
        sy0 = (dy - offset) * inv_scale_y
        sy1 = (dy + 1.0 - offset) * inv_scale_y
        out.append(0)  # PNG filter None
        py = (dy + 0.5) - center

        for dx in range(out_size):
            if bg_shape is None:
                sx0 = (dx - offset) * inv_scale_x
                sx1 = (dx + 1.0 - offset) * inv_scale_x
                pr, pg, pb, pa = sample_box_premultiplied(src_w, src_h, rgba, sx0, sy0, sx1, sy1)
                if pa <= 0.5:
                    out.extend((0, 0, 0, 0))
                else:
                    a_fg = pa / 255.0
                    r = max(0, min(255, int(round(pr / a_fg))))
                    g = max(0, min(255, int(round(pg / a_fg))))
                    b = max(0, min(255, int(round(pb / a_fg))))
                    a = max(0, min(255, int(round(pa))))
                    out.extend((r, g, b, a))
                continue

            px = (dx + 0.5) - center
            if bg_shape == "circle":
                sd = math.hypot(px, py) - (out_size * 0.48)
            else:
                sd = sdf_rounded_rect(px, py, out_size * 0.48, out_size * 0.22)

            mask_a = max(0.0, min(1.0, 0.75 - sd))
            if mask_a <= 0.0:
                out.extend((0, 0, 0, 0))
                continue

            sx0 = (dx - offset) * inv_scale_x
            sx1 = (dx + 1.0 - offset) * inv_scale_x
            pr, pg, pb, pa = sample_box_premultiplied(src_w, src_h, rgba, sx0, sy0, sx1, sy1)
            a_fg = max(0.0, min(1.0, pa / 255.0))
            bg_contrib = 255.0 * (1.0 - a_fg)
            r = max(0, min(255, int(round(pr + bg_contrib))))
            g = max(0, min(255, int(round(pg + bg_contrib))))
            b = max(0, min(255, int(round(pb + bg_contrib))))
            a = max(0, min(255, int(round(255.0 * mask_a))))
            out.extend((r, g, b, a))

    return bytes(out)


def encode_rgba_png(size: int, scanlines: bytes) -> bytes:
    def chunk(ctype: bytes, payload: bytes) -> bytes:
        crc = zlib.crc32(ctype + payload) & 0xFFFFFFFF
        return struct.pack(">I", len(payload)) + ctype + payload + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    idat = zlib.compress(scanlines, level=9)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def extract_foreground(w: int, h: int, src_px: bytes | bytearray) -> bytearray:
    """Flood-fill exterior white card pixels and unblend the anti-aliased fringe."""
    def is_exterior_white(idx: int) -> bool:
        o = idx * 4
        r, g, b, a = src_px[o], src_px[o + 1], src_px[o + 2], src_px[o + 3]
        return a < 10 or (r >= 253 and g >= 253 and b >= 253)

    bg_mask = bytearray(w * h)
    q: deque[tuple[int, int]] = deque()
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
    ring: list[tuple[int, int, int]] = []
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
    ring2: list[tuple[int, int, int]] = []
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
        best: tuple[tuple[float, float, float], float, float] | None = None
        for c_fg in candidates:
            dx, dy, dz = c_fg[0] - 255.0, c_fg[1] - 255.0, c_fg[2] - 255.0
            denom = dx * dx + dy * dy + dz * dz
            t = max(0.0, min(1.0, ((r - 255.0) * dx + (g - 255.0) * dy + (b - 255.0) * dz) / denom))
            pr, pg, pb = 255.0 + t * dx, 255.0 + t * dy, 255.0 + t * dz
            err = math.sqrt((r - pr) ** 2 + (g - pg) ** 2 + (b - pb) ** 2)
            if best is None or err < best[2]:
                best = (c_fg, t, err)
        assert best is not None
        c_fg, t, err = best
        if err <= 18.0:
            fg_px[o] = int(round(c_fg[0]))
            fg_px[o + 1] = int(round(c_fg[1]))
            fg_px[o + 2] = int(round(c_fg[2]))
            fg_px[o + 3] = int(round(255.0 * t))

    return fg_px


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    src = repo_root / "assets/branding/app_icon_source.png"
    res_dir = repo_root / "android/app/src/main/res"
    w, h, raw_rgba = decode_rgba_png(src)
    rgba = extract_foreground(w, h, raw_rgba)

    # Never generate mipmap-night-* legacy raster directories: Android's -night
    # qualifier outranks -anydpi-v26, which causes dark-mode launchers (e.g.
    # ColorOS) to bypass mipmap-anydpi-v26/ic_launcher.xml and mask a pre-rounded
    # PNG into a polygon. Night-mode adaptive backgrounds belong exclusively in
    # drawable-night/ic_launcher_background.xml.
    for folder in LEGACY_DENSITIES:
        night_dir = res_dir / folder.replace("mipmap-", "mipmap-night-")
        if night_dir.exists():
            shutil.rmtree(night_dir)

    for folder, size in ADAPTIVE_FOREGROUNDS.items():
        out_dir = res_dir / folder
        out_dir.mkdir(parents=True, exist_ok=True)
        fg_png = encode_rgba_png(size, render_centered_icon(w, h, rgba, size, scale=0.72, bg_shape=None))
        (out_dir / "ic_launcher_foreground.png").write_bytes(fg_png)
        print(f"Generated {folder}/ic_launcher_foreground.png ({size}x{size})")

    for folder, size in LEGACY_DENSITIES.items():
        out_dir = res_dir / folder
        out_dir.mkdir(parents=True, exist_ok=True)
        sq_png = encode_rgba_png(size, render_centered_icon(w, h, rgba, size, scale=0.86, bg_shape="squircle"))
        rd_png = encode_rgba_png(size, render_centered_icon(w, h, rgba, size, scale=0.78, bg_shape="circle"))
        (out_dir / "ic_launcher.png").write_bytes(sq_png)
        (out_dir / "ic_launcher_round.png").write_bytes(rd_png)
        print(f"Generated {folder}/ic_launcher*.png ({size}x{size})")

    splash_dir = res_dir / "drawable-nodpi"
    splash_dir.mkdir(parents=True, exist_ok=True)
    splash_png = encode_rgba_png(
        SPLASH_LOGO_SIZE,
        render_centered_icon(w, h, rgba, SPLASH_LOGO_SIZE, scale=0.72, bg_shape=None),
    )
    (splash_dir / "ic_splash_logo.png").write_bytes(splash_png)
    print(f"Generated drawable-nodpi/ic_splash_logo.png ({SPLASH_LOGO_SIZE}x{SPLASH_LOGO_SIZE})")


if __name__ == "__main__":
    main()
