#!/usr/bin/env python3
"""Render the filter recipes into 3D LUTs for the app's Core Image engine.

Reads   tools/local_filters.json      (fitted + hand-made recipes: grade params + runtime effect params)
        local-filters/luts/*.cube      (optional external LUTs; see local-filters/README.md)
Writes  Lumo/Resources/Filters/LUTs/<id>.png   64x64x64 LUT as a 512x512 PNG (8x8 tiles of 64x64;
                                               tile index = blue, x within tile = red, y = green)
        Lumo/Resources/Filters/filters.json    id, name, categories, lut file, runtime params, defaultIntensity
        screenshots/filters-vs-reference.png   original | reference | ours, per fitted filter
        screenshots/filters-contact-sheet.png  every filter on the full reference original.jpg

Only the colour grade is baked into the LUT. Grain, bloom and vignette are applied at runtime (sized
relative to the image); the sheets preview the vignette only. The intensity mix is done on sRGB-encoded
values, as in the app.

Usage: python3 tools/build_luts.py [--no-sheet]
"""
from __future__ import annotations

import json
import math
import re
import sys
import warnings
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

sys.path.insert(0, str(Path(__file__).resolve().parent))
from grade import SIZE, grade, grid_to_png, identity_grid, read_cube, sample_grid, srgb_to_lab, vignette  # noqa: E402
from naming import display_name, name_errors, use_brand_names  # noqa: E402

warnings.filterwarnings("ignore", message=".*encountered in matmul")   # spurious numpy/Accelerate FP flags

ROOT = Path(__file__).resolve().parent.parent
RECIPES = ROOT / "tools" / "local_filters.json"
CUBE_DIR = ROOT / "local-filters" / "luts"
WORK = ROOT / "local-filters" / "work"
ORIGINAL = ROOT / "local-filters" / "reference" / "original.jpg"
OUT_DIR = ROOT / "Lumo" / "Resources" / "Filters"
LUT_DIR = OUT_DIR / "LUTs"
SHOTS = ROOT / "screenshots"
EFFECT_KEYS = {"grain": ("amount", "size"), "bloom": ("intensity", "radius"), "vignette": ("intensity", "radius")}


def validate(doc):
    ids, errors = set(), []
    for f in doc["filters"]:
        if f["id"] in ids:
            errors.append(f"duplicate id {f['id']}")
        ids.add(f["id"])
        unknown = [c for c in f["category"] if c not in doc["categories"]]
        if unknown:
            errors.append(f"{f['id']}: unknown categories {unknown}")
        if len(f["category"]) > 2 or (len(f["category"]) == 2 and "Popular" not in f["category"]):
            errors.append(f"{f['id']}: a filter can be in Popular plus one other category")
        if not 0 <= float(f.get("defaultIntensity", 0.8)) <= 1:
            errors.append(f"{f['id']}: defaultIntensity outside 0...1")
    errors += name_errors(doc["filters"])
    if errors:
        sys.exit("\n".join(errors))


def runtime_effects(recipe):
    effects = recipe.get("effects", {})
    return {name: {k: float(effects.get(name, {}).get(k, 0)) for k in keys} for name, keys in EFFECT_KEYS.items()}


def build():
    doc = json.loads(RECIPES.read_text())
    validate(doc)
    brand = use_brand_names()   # local-filters/fit_config.json "useReferenceBrandNames" (false if absent)
    print(f"display names: {'reference (brand) names' if brand else 'brand-free fallbacks'}")
    LUT_DIR.mkdir(parents=True, exist_ok=True)
    CUBE_DIR.mkdir(parents=True, exist_ok=True)

    cubes = {p.name: p for p in sorted(CUBE_DIR.glob("*.cube"))}
    used_cubes = {f["cube"] for f in doc["filters"] if "cube" in f}
    for name in sorted(set(cubes) - used_cubes):
        stem = re.sub(r"[^a-z0-9]+", "-", Path(name).stem.lower()).strip("-")
        doc["filters"].append({"id": f"lut-{stem}", "name": Path(name).stem.replace("_", " ").title(),
                               "category": ["Imported"], "cube": name, "defaultIntensity": 1.0})
        print(f"note: {name} has no recipe; added as lut-{stem} (category Imported)")
    if any("Imported" in f["category"] for f in doc["filters"]):
        doc["categories"].append("Imported")

    identity = identity_grid()
    grids, entries = {}, []
    for f in doc["filters"]:
        if "cube" in f:
            if f["cube"] not in cubes:
                sys.exit(f"{f['id']}: missing local-filters/luts/{f['cube']}")
            grid = read_cube(cubes[f["cube"]])
        else:
            grid = grade(identity.copy(), f["grade"])
        grid_to_png(grid).save(LUT_DIR / f"{f['id']}.png", optimize=True)
        grids[f["id"]] = grid
        entries.append({"id": f["id"], "name": display_name(f, brand), "categories": f["category"], "lut": f"{f['id']}.png",
                        "defaultIntensity": float(f.get("defaultIntensity", 0.8)), **runtime_effects(f)})

    keep = {f"{e['id']}.png" for e in entries}
    for stale in LUT_DIR.glob("*.png"):
        if stale.name not in keep:
            stale.unlink()
            print(f"removed stale {stale.name}")

    catalog = {"categories": doc["categories"], "lutSize": SIZE, "filters": entries}
    (OUT_DIR / "filters.json").write_text(json.dumps(catalog, indent=2, ensure_ascii=False) + "\n")
    size_kb = sum(p.stat().st_size for p in LUT_DIR.glob("*.png")) / 1024
    print(f"{len(entries)} filters, {len(keep)} LUTs ({size_kb:.0f} KB) -> {LUT_DIR.relative_to(ROOT)}")
    for cat in doc["categories"]:
        names = [e["name"] for e in entries if cat in e["categories"]]
        print(f"  {cat} ({len(names)}): {', '.join(names)}")
    return entries, grids


# MARK: - Sheets

def fonts():
    try:
        return (ImageFont.truetype(str(ROOT / "Fonts" / "Geist-SemiBold.ttf"), 17),
                ImageFont.truetype(str(ROOT / "Fonts" / "Geist-Regular.ttf"), 13))
    except OSError:
        return ImageFont.load_default(), ImageFont.load_default()


def to_image(a):
    return Image.fromarray(np.round(np.clip(a, 0, 1) * 255).astype(np.uint8), "RGB")


def apply(grid, photo, intensity, vig):
    out = photo + (sample_grid(grid, photo) - photo) * intensity
    return vignette(out, vig["intensity"] * intensity, vig["radius"])


def colour_delta_e(a, b, step=3):
    """Mean ΔE76 after a small box-downsample, so sub-pixel misalignment doesn't count as colour error."""
    def down(x):
        h, w = (x.shape[0] // step) * step, (x.shape[1] // step) * step
        return x[:h, :w].reshape(h // step, step, w // step, step, 3).mean(axis=(1, 3))
    return float(np.linalg.norm(srgb_to_lab(down(a)) - srgb_to_lab(down(b)), axis=-1).mean())


def reference_sheet(entries, grids, width=300, groups=2):
    """original | reference | ours, `groups` triplets per row (removed duplicates are skipped)."""
    mapping_path = WORK / "mapping.json"
    if not mapping_path.exists() or not ORIGINAL.exists():
        print("no local-filters/work/mapping.json; skipping filters-vs-reference.png")
        return
    by_id = {e["id"]: e for e in entries}
    mapping = [m for m in json.loads(mapping_path.read_text()) if m["id"] in by_id]
    original = Image.open(ORIGINAL).convert("RGB")
    height = round(width * original.height / original.width)
    photo = np.asarray(original.resize((width, height), Image.LANCZOS), dtype=np.float64) / 255
    font, small = fonts()
    pad, label, gap = 8, 26, 28
    group_w = 3 * width + 2 * pad
    rows = math.ceil(len(mapping) / groups)
    sheet = Image.new("RGB", (groups * group_w + (groups - 1) * gap + 2 * pad, rows * (height + label + pad) + pad + 22),
                      (12, 12, 14))
    draw = ImageDraw.Draw(sheet)
    for g in range(groups):
        for j, title in enumerate(["original", "reference", "ours"]):
            draw.text((pad + g * (group_w + gap) + j * (width + pad), 6), title, fill=(150, 150, 155), font=small)
    for i, m in enumerate(mapping):
        e = by_id[m["id"]]
        x0 = pad + (i % groups) * (group_w + gap)
        y0 = 22 + pad + (i // groups) * (height + label + pad)
        ref = Image.open(ROOT / m["crop"]).convert("RGB").resize((width, height), Image.LANCZOS)
        ours = apply(grids[e["id"]], photo, e["defaultIntensity"], e["vignette"])
        de = colour_delta_e(ours, np.asarray(ref, dtype=np.float64) / 255)
        text = (f"{m['reference']} → {e['name']} · {'/'.join(e['categories'])} · {round(e['defaultIntensity'] * 100)}%"
                f" · dE {de:.1f} · skin {m.get('deltaESkin', 0):.1f}")
        draw.text((x0, y0 + 2), text, fill=(250, 250, 250), font=small)
        for j, tile in enumerate([to_image(photo), ref, to_image(ours)]):
            sheet.paste(tile, (x0 + j * (width + pad), y0 + label))
    path = SHOTS / "filters-vs-reference.png"
    sheet.save(path, optimize=True)
    print(f"reference sheet -> {path.relative_to(ROOT)} ({sheet.width}x{sheet.height})")


def contact_sheet(entries, grids, width=360, per_row=5):
    if not ORIGINAL.exists():
        print("no local-filters/reference/original.jpg; skipping the contact sheet")
        return
    original = Image.open(ORIGINAL).convert("RGB")
    height = round(width * original.height / original.width)
    photo = np.asarray(original.resize((width, height), Image.LANCZOS), dtype=np.float64) / 255
    rows = [("Original", "", None, 1.0, None)] + [
        (e["name"], " · ".join(e["categories"]), grids[e["id"]], e["defaultIntensity"], e["vignette"]) for e in entries]
    font, small = fonts()
    pad, label = 10, 28
    sheet = Image.new("RGB", (per_row * (width + pad) + pad, math.ceil(len(rows) / per_row) * (height + label + pad) + pad),
                      (12, 12, 14))
    draw = ImageDraw.Draw(sheet)
    for i, (name, cats, grid, intensity, vig) in enumerate(rows):
        x0, y0 = pad + (i % per_row) * (width + pad), pad + (i // per_row) * (height + label + pad)
        draw.text((x0 + 2, y0 + 2), name, fill=(250, 250, 250), font=font)
        suffix = f"{cats} · {round(intensity * 100)}%" if grid is not None else ""
        draw.text((x0 + 10 + draw.textlength(name, font=font), y0 + 6), suffix, fill=(150, 150, 155), font=small)
        tile = photo if grid is None else apply(grid, photo, intensity, vig)
        sheet.paste(to_image(tile), (x0, y0 + label))
    path = SHOTS / "filters-contact-sheet.png"
    sheet.save(path, optimize=True)
    print(f"contact sheet -> {path.relative_to(ROOT)} ({sheet.width}x{sheet.height})")


if __name__ == "__main__":
    entries, grids = build()
    if "--no-sheet" not in sys.argv:
        SHOTS.mkdir(exist_ok=True)
        reference_sheet(entries, grids)
        contact_sheet(entries, grids)
