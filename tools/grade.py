"""Shared colour model for the filter tools (fit_filters.py, build_luts.py). Tooling only.

All colour arrays are (..., 3) floats in 0...1, sRGB-encoded unless a name says linear.
The grade is applied in this order (the LUT bakes exactly this):
white balance + exposure (linear) → highlight roll-off → B&W mix → contrast S-curve → master curve
→ per-channel curves → saturation / vibrance → selective hue shifts → split toning → fade.
"""
from __future__ import annotations

import math
import re
from pathlib import Path

import numpy as np

SIZE = 64          # LUT edge
TILES = 8          # 8x8 tiles -> 512x512
BANNED = ["kodak", "fuji", "portra", "velvia", "ektachrome", "neopan", "polaroid", "cinestill", "ilford",
          "agfa", "kodachrome", "provia", "brownie", "premiere", "gold 200", "gold200", "porta"]


# MARK: - Colour helpers

def srgb_to_linear(c):
    return np.where(c <= 0.04045, c / 12.92, ((np.clip(c, 0, None) + 0.055) / 1.055) ** 2.4)


def linear_to_srgb(c):
    c = np.clip(c, 0, None)
    return np.where(c <= 0.0031308, c * 12.92, 1.055 * np.power(c, 1 / 2.4) - 0.055)


def luma(c):
    return c[..., 0] * 0.2126 + c[..., 1] * 0.7152 + c[..., 2] * 0.0722


def srgb_to_lab(c):
    lin = srgb_to_linear(np.clip(c, 0, 1))
    m = np.array([[0.4124564, 0.3575761, 0.1804375],
                  [0.2126729, 0.7151522, 0.0721750],
                  [0.0193339, 0.1191920, 0.9503041]])
    xyz = lin @ m.T / np.array([0.95047, 1.0, 1.08883])
    f = np.where(xyz > 216 / 24389, np.cbrt(xyz), (24389 / 27 * xyz + 16) / 116)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], axis=-1)


def hue_rgb(degrees):
    """Fully saturated colour for a hue, with its luminance removed (a pure tint direction)."""
    h = (degrees % 360) / 60
    x = 1 - abs(h % 2 - 1)
    r, g, b = [(1, x, 0), (x, 1, 0), (0, 1, x), (0, x, 1), (x, 0, 1), (1, 0, x)][int(h) % 6]
    tint = np.array([r, g, b], dtype=np.float64)
    return tint - luma(tint)


def hue_degrees(c):
    """HSV hue in degrees (0...360) for (..., 3) colours."""
    r, g, b = c[..., 0], c[..., 1], c[..., 2]
    mx, mn = c.max(axis=-1), c.min(axis=-1)
    d = np.where(mx - mn < 1e-6, 1e-6, mx - mn)
    h = np.where(mx == r, ((g - b) / d) % 6, np.where(mx == g, (b - r) / d + 2, (r - g) / d + 4))
    return h * 60


def rotate_about_grey(c, degrees):
    """Rotate colours about the grey axis by per-pixel angles (Rodrigues), then restore luma."""
    th = np.radians(degrees)[..., None]
    k = np.ones(3) / math.sqrt(3)
    cross = np.cross(np.broadcast_to(k, c.shape), c)
    dot = (c * k).sum(axis=-1, keepdims=True)
    out = c * np.cos(th) + cross * np.sin(th) + k * dot * (1 - np.cos(th))
    return out + (luma(c) - luma(out))[..., None]


def monotone_curve(points):
    """Fritsch-Carlson monotone cubic through control points; returns f(x) for arrays."""
    pts = sorted((float(x), float(y)) for x, y in points)
    xs = np.array([p[0] for p in pts])
    ys = np.maximum.accumulate(np.array([p[1] for p in pts]))
    if len(xs) == 2:
        return lambda v: np.interp(v, xs, ys)
    d = np.diff(ys) / np.diff(xs)
    m = np.concatenate([[d[0]], (d[:-1] + d[1:]) / 2, [d[-1]]])
    for i in range(len(d)):
        if d[i] == 0:
            m[i] = m[i + 1] = 0
        else:
            a, b = m[i] / d[i], m[i + 1] / d[i]
            s = a * a + b * b
            if s > 9:
                t = 3 / math.sqrt(s)
                m[i], m[i + 1] = t * a * d[i], t * b * d[i]

    def f(v):
        v = np.clip(v, xs[0], xs[-1])
        i = np.clip(np.searchsorted(xs, v) - 1, 0, len(xs) - 2)
        h = xs[i + 1] - xs[i]
        t = (v - xs[i]) / h
        h00, h10 = 2 * t**3 - 3 * t**2 + 1, t**3 - 2 * t**2 + t
        h01, h11 = -2 * t**3 + 3 * t**2, t**3 - t**2
        return h00 * ys[i] + h10 * h * m[i] + h01 * ys[i + 1] + h11 * h * m[i + 1]

    return f


# MARK: - Grade

def hue_shift(c, band):
    """Selective hue: colours near band['hue'] (± width) rotate by 'shift' degrees, scale chroma by 1+sat
    and move lightness by 'lum' (like an HSL panel; lum is what lets a deep blue sky turn pale)."""
    hue = hue_degrees(c)
    dist = np.abs((hue - band["hue"] + 180) % 360 - 180)
    width = max(band.get("width", 45.0), 1.0)
    chroma = c.max(axis=-1) - c.min(axis=-1)
    w = np.where(dist < width, 0.5 * (1 + np.cos(np.pi * dist / width)), 0.0) * np.clip(chroma * 6, 0, 1)
    out = rotate_about_grey(c, band.get("shift", 0.0) * w)
    y = luma(out)[..., None]
    return y + (out - y) * (1 + band.get("sat", 0.0) * w)[..., None] + (band.get("lum", 0.0) * w)[..., None]


def grade(rgb, g):
    """Apply a recipe's grade to sRGB-encoded colours (..., 3)."""
    c = srgb_to_linear(rgb)

    t, tint = g.get("temperature", 0.0), g.get("tint", 0.0)
    gains = np.array([1 + 0.36 * t, 1 + 0.03 * t - 0.18 * tint, 1 - 0.44 * t])
    gains = gains / luma(gains)
    c = c * gains * 2 ** g.get("exposure", 0.0)

    rolloff = g.get("rolloff", 0.0)
    knee = 1 - max(rolloff, 0.02)
    c = np.where(c > knee, knee + (1 - knee) * np.tanh((c - knee) / (1 - knee)), c)
    c = linear_to_srgb(np.clip(c, 0, 1))

    if "bw" in g:
        w = np.array(g["bw"], dtype=np.float64)
        y = (c * (w / w.sum())).sum(axis=-1, keepdims=True)
        c = np.repeat(y, 3, axis=-1)

    k = g.get("contrast", 0.0)
    if k:
        c = c - k * np.sin(2 * np.pi * c) / (2 * np.pi)

    curves = g.get("curves", {})
    if "rgb" in curves:
        c = monotone_curve(curves["rgb"])(c)
    for i, ch in enumerate("rgb"):
        if ch in curves:
            c[..., i] = monotone_curve(curves[ch])(c[..., i])

    y = luma(c)[..., None]
    c = y + (c - y) * g.get("saturation", 1.0)
    vib = g.get("vibrance", 0.0)
    if vib:
        chroma = (c.max(axis=-1) - c.min(axis=-1))[..., None]
        skinish = ((c[..., 0] > c[..., 1]) & (c[..., 1] > c[..., 2]))[..., None]
        amount = vib * (1 - np.clip(chroma, 0, 1)) ** 2 * np.where(skinish, 0.4, 1.0)
        c = y + (c - y) * (1 + amount)

    for band in g.get("hueShifts", []):
        c = hue_shift(np.clip(c, 0, 1), band)

    split = g.get("split")
    if split:
        y = np.clip(luma(c), 0, 1)[..., None]
        c = c + hue_rgb(split["shadowHue"]) * split["shadowSat"] * (1 - y) ** 2
        c = c + hue_rgb(split["highlightHue"]) * split["highlightSat"] * y**2

    fade = g.get("fade", 0.0)
    c = fade + (1 - fade) * c
    return np.clip(c, 0, 1)


def vignette(img, intensity, radius):
    """Approximation of the app's runtime vignette, for sheets and fitting (multiplies sRGB values)."""
    if intensity <= 0:
        return img
    h, w = img.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w]
    d = np.hypot((xx - w / 2) / (w / 2), (yy - h / 2) / (h / 2)) / math.sqrt(2)
    fall = np.clip((d - radius * 0.5) / (1 - radius * 0.5), 0, 1) ** 2
    return img * (1 - intensity * 0.6 * fall)[..., None]


# MARK: - LUT grids

def identity_grid():
    """(64, 64, 64, 3) indexed [b, g, r] with values r, g, b in 0...1."""
    v = np.linspace(0, 1, SIZE)
    b, g, r = np.meshgrid(v, v, v, indexing="ij")
    return np.stack([r, g, b], axis=-1)


def grid_to_png(grid):
    """[b, g, r] grid -> 512x512 RGB image (tile = blue index, x = red, y = green)."""
    from PIL import Image
    q = np.round(np.clip(grid, 0, 1) * 255).astype(np.uint8)
    img = np.zeros((SIZE * TILES, SIZE * TILES, 3), dtype=np.uint8)
    for b in range(SIZE):
        ty, tx = divmod(b, TILES)
        img[ty * SIZE:(ty + 1) * SIZE, tx * SIZE:(tx + 1) * SIZE] = q[b]
    return Image.fromarray(img, "RGB")


def sample_grid(grid, rgb):
    """Trilinear lookup of colours (..., 3) in a [b, g, r] grid of any edge size."""
    n = grid.shape[0]
    p = np.clip(rgb, 0, 1) * (n - 1)
    i0 = np.floor(p).astype(int)
    i1 = np.minimum(i0 + 1, n - 1)
    f = p - i0
    r0, g0, b0 = i0[..., 0], i0[..., 1], i0[..., 2]
    r1, g1, b1 = i1[..., 0], i1[..., 1], i1[..., 2]
    fr, fg, fb = f[..., 0:1], f[..., 1:2], f[..., 2:3]
    c00 = grid[b0, g0, r0] * (1 - fr) + grid[b0, g0, r1] * fr
    c01 = grid[b0, g1, r0] * (1 - fr) + grid[b0, g1, r1] * fr
    c10 = grid[b1, g0, r0] * (1 - fr) + grid[b1, g0, r1] * fr
    c11 = grid[b1, g1, r0] * (1 - fr) + grid[b1, g1, r1] * fr
    return (c00 * (1 - fg) + c01 * fg) * (1 - fb) + (c10 * (1 - fg) + c11 * fg) * fb


def read_cube(path: Path):
    """Parse an Adobe .cube 3D LUT (red fastest) and resample it to a 64-edge [b, g, r] grid."""
    size, rows = None, []
    domain_min, domain_max = np.zeros(3), np.ones(3)
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#") or line.upper().startswith("TITLE"):
            continue
        key = line.split()[0].upper()
        if key == "LUT_3D_SIZE":
            size = int(line.split()[1])
        elif key == "DOMAIN_MIN":
            domain_min = np.array([float(v) for v in line.split()[1:4]])
        elif key == "DOMAIN_MAX":
            domain_max = np.array([float(v) for v in line.split()[1:4]])
        elif key == "LUT_1D_SIZE":
            raise ValueError(f"{path.name}: 1D LUTs are not supported")
        elif re.match(r"^[-+0-9.eE]", line):
            rows.append([float(v) for v in line.split()[:3]])
    if not size or len(rows) != size**3:
        raise ValueError(f"{path.name}: expected LUT_3D_SIZE and {size and size**3} rows, got {len(rows)}")
    src = np.array(rows).reshape(size, size, size, 3)   # [b, g, r] because red varies fastest
    src = (src - domain_min) / (domain_max - domain_min)
    return src if size == SIZE else sample_grid(src, identity_grid())
