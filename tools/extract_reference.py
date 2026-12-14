#!/usr/bin/env python3
"""Extract reference data from editor screenshots (tooling only; nothing here is bundled).

Input:  local-filters/reference/original.jpg, local-filters/reference/screenshots/*
Output: local-filters/work/reference.json, local-filters/work/crops/<slug>.png

Per screenshot: filter name (Vision OCR of the name pill), selected category tab (OCR + darkest text),
photo crop (auto-detected against the flat cream background) and default intensity (slider knob).
"""
import json
import re
import subprocess
import sys
from pathlib import Path

import io
import unicodedata

import warnings

import numpy as np

warnings.filterwarnings("ignore", message=".*encountered in matmul")   # spurious numpy/Accelerate FP flags
from PIL import Image, ImageCms

ROOT = Path(__file__).resolve().parent.parent
REF = ROOT / "local-filters" / "reference"
WORK = ROOT / "local-filters" / "work"
CROPS = WORK / "crops"
OCR_SCRIPT = ROOT / "tools" / "extract_reference.swift"
IMAGE_EXT = {".jpg", ".jpeg", ".png", ".heic"}
KNOWN_CATEGORIES = ["Popular", "Film", "Polaroid", "Bright", "Dark", "B&W", "Warm", "Vintage", "Cool",
                    "Autumn", "Retro", "Cinematic", "Pop", "Travel"]


CYRILLIC_LOOKALIKES = str.maketrans("аеорсхуАЕОРСХ", "aeopcxyAEOPCX")


def norm(text):
    """Comparison key: lowercase ASCII letters and digits only ("Ciné Green" == "cine green", Cyrillic look-alikes fixed)."""
    text = unicodedata.normalize("NFKD", text.translate(CYRILLIC_LOOKALIKES))
    return re.sub(r"[^a-z0-9&]+", "", text.encode("ascii", "ignore").decode().lower())


def category_of(word):
    """Exact (normalised) category match; partial words cut off at the screen edge don't count."""
    return next((c for c in KNOWN_CATEGORIES if norm(c) == norm(word)), None)


def slugify(name):
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-") or "unnamed"


def load_srgb(path):
    """Open an image and convert it to sRGB through its embedded ICC profile (screenshots can be P3)."""
    im = Image.open(path)
    icc = im.info.get("icc_profile")
    im = im.convert("RGB")
    if icc:
        src = ImageCms.ImageCmsProfile(io.BytesIO(icc))
        if "srgb" not in ImageCms.getProfileDescription(src).lower():
            im = ImageCms.profileToProfile(im, src, ImageCms.createProfile("sRGB"), outputMode="RGB")
    return im


def run_ocr(paths):
    out = subprocess.run(["swift", str(OCR_SCRIPT), *map(str, paths)], check=True, capture_output=True, text=True)
    return json.loads(out.stdout)


def split_words(observations):
    """Vision can merge neighbouring tabs ("Polaroid Bright"); split them with proportional boxes."""
    words = []
    for o in observations:
        text = o["text"].strip()
        x, y, w, h = o["box"]
        parts = text.split()
        total = sum(len(p) for p in parts) + max(0, len(parts) - 1)
        cursor = 0
        for p in parts:
            px = x + w * cursor / total
            pw = w * len(p) / total
            words.append({"text": p, "box": [px, y, pw, h]})
            cursor += len(p) + 1
    return words


def read_name(observations, width, height):
    """The name pill: uppercase text in the top band (10–20 % of the height), left half."""
    candidates = [o for o in observations
                  if 0.10 * height < o["box"][1] < 0.20 * height and o["box"][0] < 0.5 * width
                  and any(c.isalpha() for c in o["text"]) and o["text"].strip().lower() != "save"]
    if not candidates:
        return None
    best = min(candidates, key=lambda o: o["box"][0])
    return best["text"].strip().title()


def category_row(observations, height):
    return [w for w in split_words(observations) if 0.72 * height < w["box"][1] < 0.78 * height]


def read_category(observations, lum, height):
    """Selected tab = the category word in the category row whose glyphs are darkest."""
    row = [w for w in category_row(observations, height) if category_of(w["text"])]
    best, best_dark = None, 255.0
    for w in row:
        x, y, bw, bh = (int(round(v)) for v in w["box"])
        patch = lum[max(0, y):y + bh, max(0, x):x + bw]
        if patch.size == 0:
            continue
        dark = float(np.percentile(patch, 3))
        if dark < best_dark:
            best, best_dark = w["text"], dark
    if best is None or best_dark > 90:
        return "Unknown"
    return category_of(best)


def read_strip(observations, width, height):
    """Thumbnail labels left to right (skips "None" and labels cut off at the screen edges)."""
    labels = [o for o in observations if 0.86 * height < o["box"][1] < 0.89 * height
              and o["box"][0] > 4 and o["box"][0] + o["box"][2] < width - 4 and o["text"].strip().lower() != "none"]
    return [o["text"].strip().title() for o in sorted(labels, key=lambda o: o["box"][0])]


def merge_orders(sequences):
    """Merge partial left-to-right sequences (normalised keys) into one order. Unknown names are placed next to
    their nearest known neighbour; sequences with no known name wait for a later pass."""
    order, pending = [], [list(dict.fromkeys(s)) for s in sequences if s]
    while pending:
        progressed, waiting = False, []
        for seq in pending:
            if order and not any(n in order for n in seq):
                waiting.append(seq)
                continue
            progressed = True
            anchor = next((i for i, n in enumerate(seq) if n in order), None)
            if anchor is None:
                order.extend(seq)
                continue
            for i in range(anchor - 1, -1, -1):              # before the first known name, right to left
                if seq[i] not in order:
                    order.insert(order.index(seq[i + 1]), seq[i])
            for i in range(anchor + 1, len(seq)):            # after it, left to right
                if seq[i] not in order:
                    order.insert(order.index(seq[i - 1]) + 1, seq[i])
        if not progressed:
            order.extend(n for seq in waiting for n in seq if n not in order)
            break
        pending = waiting
    return order


def find_photo(rgb, original_aspect):
    """Bounds of the photo rectangle: rows/columns that mostly differ from the cream background."""
    h, w, _ = rgb.shape
    bg = np.median(rgb[int(h * 0.2):int(h * 0.22), :, :].reshape(-1, 3), axis=0)
    band = slice(int(h * 0.17), int(h * 0.62))   # between the name pill and the HOLD button
    region = rgb[band].astype(float)
    diff = np.abs(region - bg).max(axis=2) > 18
    rows = np.where(diff.mean(axis=1) > 0.6)[0]
    if rows.size == 0:
        return None
    top, bottom = rows[0] + band.start, rows[-1] + band.start + 1
    cols = np.where(np.abs(rgb[top:bottom].astype(float) - bg).max(axis=2).__gt__(18).mean(axis=0) > 0.6)[0]
    if cols.size == 0:
        return None
    left, right = cols[0], cols[-1] + 1
    aspect = (right - left) / (bottom - top)
    fixed = None
    if abs(aspect - original_aspect) / original_aspect >= 0.03 and right - left < (bottom - top) * original_aspect:
        # A near-white photo edge (bright wall, sky) blends into the cream background and cuts the width short;
        # top, bottom and left are reliable, so take the width from the original's aspect ratio.
        fixed = f"width {right - left}px → {round((bottom - top) * original_aspect)}px from the 3:2 aspect"
        right = min(w, left + round((bottom - top) * original_aspect))
        aspect = (right - left) / (bottom - top)
    return {"box": [int(left), int(top), int(right), int(bottom)], "aspect": aspect, "fixed": fixed,
            "aspectOK": abs(aspect - original_aspect) / original_aspect < 0.03}


def find_slider(lum, height):
    """Track = the row with the longest dark run near the bottom; knob centre = middle of the white gap."""
    band_top, band_bottom = int(height * 0.66), int(height * 0.74)
    dark_counts = (lum[band_top:band_bottom] < 80).sum(axis=1)
    if dark_counts.max() < 40:
        return None
    y = band_top + int(np.argmax(dark_counts))
    row = lum[y]
    dark = np.where(row < 80)[0]
    start, fill_end = int(dark[0]), int(dark[-1])
    grey = np.where((row > 150) & (row < 238))[0]
    after = grey[grey > fill_end + 4]
    if after.size == 0:            # knob at the far right: fill reaches the end
        return {"track": [start, fill_end], "knob": fill_end, "intensity": 1.0, "y": y}
    end = int(after[-1])
    gap_end = int(after[0])
    knob = (fill_end + gap_end) / 2
    raw = (knob - start) / max(1, end - start)
    value = round(min(1.0, max(0.0, raw)) * 20) / 20
    return {"track": [start, end], "knob": knob, "raw": round(raw, 3), "intensity": value, "y": y}


def base_name(stem, stems):
    """'Amalfi 2' → 'Amalfi' when 'Amalfi' is another screenshot (a second copy of the same filter)."""
    m = re.match(r"^(.*?)\s*\(?(\d+)\)?$", stem)
    if m and m.group(1) and norm(m.group(1)) in {norm(x) for x in stems if x != stem}:
        return m.group(1)
    return stem


def analyse(path, observations, original_aspect):
    rgb = np.asarray(load_srgb(path))
    lum = rgb[..., 0] * 0.299 + rgb[..., 1] * 0.587 + rgb[..., 2] * 0.114
    h, w = rgb.shape[:2]
    return {
        "path": path, "rgb": rgb,
        "ocrName": read_name(observations, w, h),
        "category": read_category(observations, lum, h),
        "tabs": [category_of(x["text"]) for x in sorted(category_row(observations, h), key=lambda x: x["box"][0])
                 if category_of(x["text"])],
        "strip": [norm(x) for x in read_strip(observations, w, h)],
        "photo": find_photo(rgb, original_aspect),
        "slider": find_slider(lum, h),
    }


def main():
    shots = sorted(p for p in (REF / "screenshots").iterdir() if p.suffix.lower() in IMAGE_EXT)
    stems = [p.stem for p in shots]
    original = load_srgb(REF / "original.jpg")
    original_aspect = original.width / original.height
    ocr = run_ocr(shots)
    CROPS.mkdir(parents=True, exist_ok=True)
    for old in CROPS.glob("*.png"):
        old.unlink()

    groups, mismatches, problems, fixes = {}, [], [], []
    for path in shots:
        a = analyse(path, ocr.get(str(path), []), original_aspect)
        name = base_name(path.stem, stems)          # the file name is the source of truth
        if not a["ocrName"]:
            problems.append(f"{path.name}: name pill not read")
        elif norm(a["ocrName"]) != norm(name):
            mismatches.append(f"{path.name}: file name '{name}' vs pill '{a['ocrName']}'")
        if a["category"] == "Unknown":
            problems.append(f"{path.name}: selected category not found")
        if not a["photo"]:
            problems.append(f"{path.name}: photo crop not found")
        elif a["photo"]["fixed"]:
            fixes.append(f"{path.name}: crop {a['photo']['fixed']}")
        if a["photo"] and not a["photo"]["aspectOK"]:
            problems.append(f"{path.name}: crop aspect {a['photo']['aspect']:.3f} vs {original_aspect:.3f}")
        if not a["slider"]:
            problems.append(f"{path.name}: slider not found")
        groups.setdefault(norm(name), {"name": name, "shots": []})["shots"].append(a)

    # Strip order (all filters, one continuous list) and category tab order, merged from every screenshot.
    alias = {}
    for key, g in groups.items():
        alias[key] = key
        for a in g["shots"]:
            if a["ocrName"]:
                alias.setdefault(norm(a["ocrName"]), key)
    strip_order = [alias[n] for n in merge_orders([[n for n in a["strip"] if n in alias]
                                                   for g in groups.values() for a in g["shots"]])]
    strip_order = list(dict.fromkeys(strip_order))
    tab_order = merge_orders([a["tabs"] for g in groups.values() for a in g["shots"]])
    unplaced = [g["name"] for k, g in groups.items() if k not in strip_order]

    results, merged = [], []
    for key, g in groups.items():
        shots_ = g["shots"]
        best = max(shots_, key=lambda a: (a["photo"] is not None, (a["slider"] or {}).get("intensity", 0)))
        categories = list(dict.fromkeys(a["category"] for a in shots_ if a["category"] != "Unknown"))
        categories.sort(key=lambda c: tab_order.index(c) if c in tab_order else 99)
        if len(shots_) > 1:
            merged.append(f"{g['name']}: {', '.join(a['path'].name for a in shots_)} → {'/'.join(categories)} "
                          f"(fitted from {best['path'].name})")
        entry = {"name": g["name"], "slug": slugify(g["name"]), "categories": categories or ["Unknown"],
                 "category": (categories or ["Unknown"])[0], "screenshot": best["path"].name,
                 "screenshots": [a["path"].name for a in shots_], "ocrName": best["ocrName"]}
        if best["photo"]:
            l, t, r, b = best["photo"]["box"]
            crop_path = CROPS / f"{entry['slug']}.png"
            Image.fromarray(best["rgb"][t:b, l:r]).save(crop_path)
            entry.update(crop=str(crop_path.relative_to(ROOT)), cropBox=best["photo"]["box"],
                         aspect=round(best["photo"]["aspect"], 4))
        slider = best["slider"] or {}
        entry.update(intensity=slider.get("intensity"), sliderRaw=slider.get("raw", 1.0 if slider else None))
        entry["stripIndex"] = strip_order.index(key) if key in strip_order else 999
        results.append(entry)

    results.sort(key=lambda e: e["stripIndex"])
    WORK.mkdir(parents=True, exist_ok=True)
    (WORK / "reference.json").write_text(json.dumps({
        "original": "local-filters/reference/original.jpg",
        "categoryOrder": tab_order,
        "stripOrder": [groups[k]["name"] for k in strip_order],
        "references": results}, indent=2, ensure_ascii=False) + "\n")

    print(f"Screenshots: {len(shots)}  filters: {len(results)}")
    print(f"Category tabs: {' → '.join(tab_order)}")
    for c in tab_order:
        print(f"  {c:<10} {', '.join(e['name'] for e in results if c in e['categories'])}")
    print(f"File name / OCR mismatches: {mismatches or 'none'}")
    print(f"Merged screenshots: {merged or 'none'}")
    print(f"Not placed in the strip order: {unplaced or 'none'}")
    print(f"Fixed: {fixes or 'none'}")
    print(f"Problems: {problems or 'none'}")
    return 0 if not problems else 1


if __name__ == "__main__":
    sys.exit(main())
