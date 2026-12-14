#!/usr/bin/env python3
"""Fit our filter recipes to the reference crops (tooling only; nothing here is bundled).

Reads   local-filters/work/reference.json  (from tools/extract_reference.py)
        local-filters/reference/original.jpg
        local-filters/fit_config.json      (reference slug -> our original id + name, optional tweaks)
Writes  tools/local_filters.json           fitted recipes ("source": "fit"); hand-made ones only for categories with no fit
        local-filters/work/mapping.json    reference name -> our id/name, category, default %, ΔE, effects

Fits run in parallel and are cached per reference in local-filters/work/fits/ (keyed by crop, intensity,
config weights/tweak/effects and MODEL_VERSION), so renaming or re-tuning one look refits only that one.
Near-duplicates (mean ΔE < 2 on original.jpg at default strength) are removed (the worse fit goes);
pairs between 2 and 3 are reported in local-filters/work/duplicates.json.

Usage: python3 tools/fit_filters.py
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import warnings

os.environ.setdefault("OPENBLAS_NUM_THREADS", "1")
os.environ.setdefault("OMP_NUM_THREADS", "1")
os.environ.setdefault("VECLIB_MAXIMUM_THREADS", "1")
import numpy as np

warnings.filterwarnings("ignore", message=".*encountered in matmul")   # spurious numpy/Accelerate FP flags
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fit_model import Model, delta_e, fit                     # noqa: E402
from grade import grade, luma, srgb_to_lab, vignette          # noqa: E402
from naming import display_name, entries, name_errors, use_brand_names  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / "local-filters" / "work"
CONFIG = ROOT / "local-filters" / "fit_config.json"
RECIPES = ROOT / "tools" / "local_filters.json"
CATEGORIES = ["Popular", "Film", "Instant", "Bright", "Dark", "B&W", "Warm", "Vintage", "Cool",
              "Autumn", "Retro", "Cinematic", "Pop", "Travel"]
RENAME = {"Polaroid": "Instant"}
FIT_STEP = 6          # analysis grid = crop / 6
BORDER = 4            # crop pixels ignored at each edge (edge blending in the screenshot)
SKIN = [(.700, .175, .770, .285), (.218, .365, .252, .405)]
NEUTRAL = [(.700, .370, .745, .500), (.06, .76, .38, .88), (.38, .235, .50, .28), (.945, .15, .99, .85)]
FLAT = [(.03, .02, .30, .14), (.955, .20, .985, .70)]          # sky + wall, for grain
BAND_HUES = [0, 35, 60, 110, 170, 215, 260, 300]
WORKERS = 8
KEEP_IDS = {"coast", "reel", "lilac", "bask"}   # existing ids that must stay


def load_pair(entry, original):
    crop = Image.open(ROOT / entry["crop"]).convert("RGB")
    crop = crop.crop((BORDER, BORDER, crop.width - BORDER, crop.height - BORDER))
    full_w, full_h = crop.width + 2 * BORDER, crop.height + 2 * BORDER
    orig = original.resize((full_w, full_h), Image.LANCZOS).crop((BORDER, BORDER, full_w - BORDER, full_h - BORDER))
    return np.asarray(orig, dtype=np.float64) / 255, np.asarray(crop, dtype=np.float64) / 255


def box_down(a, step):
    h, w = (a.shape[0] // step) * step, (a.shape[1] // step) * step
    return a[:h, :w].reshape(h // step, step, w // step, step, -1).mean(axis=(1, 3))


def region_mask(shape, boxes):
    h, w = shape[:2]
    m = np.zeros((h, w), bool)
    for x0, y0, x1, y1 in boxes:
        m[int(y0 * h):int(y1 * h), int(x0 * w):int(x1 * w)] = True
    return m


def blur(a, sigma):
    radius = max(1, int(3 * sigma))
    k = np.exp(-0.5 * (np.arange(-radius, radius + 1) / sigma) ** 2)
    k /= k.sum()
    a = np.apply_along_axis(lambda v: np.convolve(np.pad(v, radius, mode="edge"), k, "valid"), 0, a)
    return np.apply_along_axis(lambda v: np.convolve(np.pad(v, radius, mode="edge"), k, "valid"), 1, a)


def vignette_factor(shape, intensity, radius=0.8):
    return vignette(np.ones(shape[:2] + (1,)), intensity, radius)[..., 0]


def estimate_vignette(model_img, target):
    h, w = target.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w]
    d = np.hypot((xx - w / 2) / (w / 2), (yy - h / 2) / (h / 2)) / np.sqrt(2)
    q = (luma(target) + 0.02) / (luma(model_img) + 0.02)
    drop = 1 - np.median(q[d > 0.85]) / np.median(q[d < 0.4])
    return float(np.clip(drop / 0.6, 0, 1)) if drop > 0.04 else 0.0


def estimate_bloom(orig, model_img, target):
    highlights = np.clip((luma(orig) - 0.75) / 0.25, 0, 1)
    if highlights.mean() < 0.002:
        return 0.0
    basis = blur(highlights, 0.02 * max(orig.shape[:2])) - highlights
    resid = luma(target) - luma(model_img)
    k = float((basis * resid).sum() / max((basis * basis).sum(), 1e-9))
    corr = float(np.corrcoef(basis.ravel(), resid.ravel())[0, 1])
    return float(np.clip(k, 0, 0.6)) if (corr > 0.3 and k > 0.05) else 0.0


def estimate_grain(orig_full, crop_full):
    def hp_std(img, boxes):
        y = luma(img)
        hp = y - blur(y, 1.5)
        return float(hp[region_mask(img.shape, boxes)].std())
    s_ref, s_orig = hp_std(crop_full, FLAT), hp_std(orig_full, FLAT)
    excess = s_ref - s_orig
    amount = float(np.clip(excess / 0.02, 0.05, 0.5)) if (excess > 0.004 and s_ref > 1.5 * s_orig) else 0.0
    return amount, s_ref, s_orig


def fit_reference(entry, original, cfg):
    orig_full, crop_full = load_pair(entry, original)
    orig, crop = box_down(orig_full, FIT_STEP), box_down(crop_full, FIT_STEP)
    intensity = entry.get("intensity") or 1.0
    flags = []
    if intensity > 0.2:
        raw = orig + (crop - orig) / intensity
        target = np.clip(raw, 0, 1)
        clamped = np.abs(raw - target).max(axis=-1) > 0.01
    else:
        target, clamped = crop, np.zeros(crop.shape[:2], bool)
        flags.append("low intensity: fitted at reference strength")

    weights = np.ones(crop.shape[:2])
    weights[region_mask(crop.shape, SKIN)] *= 4
    weights[region_mask(crop.shape, NEUTRAL)] *= 3
    weights[clamped] *= 0.2
    for k, v in cfg.get("weights", {}).items():
        if k == "skin":
            weights[region_mask(crop.shape, SKIN)] *= v

    src, tgt, w = orig.reshape(-1, 3), target.reshape(-1, 3), weights.ravel()
    chroma = np.hypot(*np.moveaxis(srgb_to_lab(target)[..., 1:], -1, 0)).mean()
    bw = chroma < 5
    model = Model(bw=bw)
    p, cost = fit(model, model.zeros(), src, tgt, w)
    graded = grade(orig, model.recipe(p))

    vig = estimate_vignette(graded, target)
    vfac = vignette_factor(target.shape, vig).ravel() if vig else 1.0
    if vig:
        p, cost = fit(model, p, src, tgt, w, vfac)

    # Greedy selective hue bands (up to 3), kept only when they clearly help. Every candidate is fitted
    # from scratch on the same fixed subsample, so costs are comparable; the winner is refitted on all pixels.
    sub = np.random.default_rng(7).choice(len(src), size=min(6000, len(src)), replace=False)
    vsub = np.broadcast_to(np.asarray(vfac, dtype=float), (len(src),))[sub]
    sub_fit = lambda m: fit(m, m.zeros(), src[sub], tgt[sub], w[sub], vsub, iters=25)
    bands, sub_cost = [], sub_fit(Model(bw=bw))[1]
    for _ in range(0 if bw else 3):
        trials = [(bands + [{"hue": h, "width": 45.0}]) for h in BAND_HUES if all(b["hue"] != h for b in bands)]
        scored = [(sub_fit(Model(t, bw=bw))[1], t) for t in trials]
        best_cost, best_bands = min(scored, key=lambda s: s[0])
        if best_cost >= sub_cost * 0.97:
            break
        bands, sub_cost = best_bands, best_cost
    if bands:
        model = Model(bands, bw=bw)
        p, cost = fit(model, model.zeros(), src, tgt, w, vfac, iters=40)

    recipe = model.recipe(p)
    recipe = merge(recipe, cfg.get("tweak", {}))
    graded = grade(orig, recipe) * (vignette_factor(target.shape, vig)[..., None] if vig else 1)
    bloom = estimate_bloom(orig, graded, target)
    grain, s_ref, s_orig = estimate_grain(orig_full, crop_full)

    effects = {"grain": {"amount": round(grain, 3), "size": 1.0},
               "bloom": {"intensity": round(bloom, 3), "radius": 0.02},
               "vignette": {"intensity": round(vig, 3), "radius": 0.8}}
    effects = merge(effects, cfg.get("effects", {}))
    vfinal = vignette_factor(target.shape, effects["vignette"]["intensity"] * intensity)[..., None]
    full = grade(orig, recipe)
    ours = (orig + (full - orig) * intensity) * vfinal
    stats = {"deltaE": round(delta_e(ours, crop), 2),
             "deltaEFull": round(delta_e(full * vignette_factor(target.shape, effects["vignette"]["intensity"])[..., None], target), 2),
             "deltaESkin": round(float(np.linalg.norm(srgb_to_lab(ours) - srgb_to_lab(crop), axis=-1)[region_mask(crop.shape, SKIN)].mean()), 2),
             "noise": [round(s_ref, 4), round(s_orig, 4)], "bands": len(model.bands), "bw": bool(bw), "flags": flags}
    return rounded(recipe), effects, stats


def merge(base, extra):
    out = dict(base)
    for k, v in extra.items():
        out[k] = merge(out[k], v) if isinstance(v, dict) and isinstance(out.get(k), dict) else v
    return out


def rounded(x):
    if isinstance(x, float):
        return round(x, 4)
    if isinstance(x, dict):
        return {k: rounded(v) for k, v in x.items()}
    if isinstance(x, list):
        return [rounded(v) for v in x]
    return x


MODEL_VERSION = "2"   # bump when the fit code changes, to invalidate cached fits
FITS = WORK / "fits"
NAME_RE = re.compile(r"^[A-Z][a-z]{2,7}$")                         # an original name: one word, 3-8 letters
APPROVED_RE = re.compile(r"^[A-Za-z0-9]+( [A-Za-z0-9]+){0,2}$")      # approved display name: 1-3 words, digits ok
ID_RE = re.compile(r"^[a-z]{3,8}$")


def cache_key(entry, cfg):
    crop = (ROOT / entry["crop"]).read_bytes()
    keyed = {k: cfg.get(k) for k in ("weights", "tweak", "effects")}
    blob = json.dumps([MODEL_VERSION, entry.get("intensity"), keyed], sort_keys=True).encode() + crop
    return hashlib.sha256(blob).hexdigest()[:16]


def fit_job(args):
    entry, cfg, original_path = args
    key = cache_key(entry, cfg)
    cache = FITS / f"{entry['slug']}.json"
    if cache.exists():
        cached = json.loads(cache.read_text())
        if cached.get("key") == key:
            return entry["slug"], cached["recipe"], cached["effects"], cached["stats"], 0.0
    started = time.time()
    original = Image.open(original_path).convert("RGB")
    recipe, effects, stats = fit_reference(entry, original, cfg)
    cache.write_text(json.dumps({"key": key, "recipe": recipe, "effects": effects, "stats": stats}))
    return entry["slug"], recipe, effects, stats, round(time.time() - started, 1)


def apply_full(orig, f):
    """Our filter on the original at its default intensity (sRGB mix), with vignette."""
    full = grade(orig, f["grade"])
    t = f["defaultIntensity"]
    out = orig + (full - orig) * t
    v = f["effects"]["vignette"]["intensity"] * t
    return np.clip(out * (vignette_factor(orig.shape, v)[..., None] if v else 1), 0, 1)


def near_duplicates(filters, mapping, original):
    small = original.copy()
    small.thumbnail((600, 600), Image.LANCZOS)
    orig = np.asarray(small, dtype=np.float64) / 255
    labs = {f["id"]: srgb_to_lab(apply_full(orig, f)) for f in filters}
    score = {m["id"]: m["deltaE"] for m in mapping}
    ids = [f["id"] for f in filters]
    pairs = []
    for i, a in enumerate(ids):
        for b in ids[i + 1:]:
            d = float(np.linalg.norm(labs[a] - labs[b], axis=-1).mean())
            if d < 3:
                pairs.append((round(d, 2), a, b))
    pairs.sort()
    removed, close = [], []
    gone = set()
    for d, a, b in pairs:
        if a in gone or b in gone:
            continue
        if d < 2:
            loser = a if score.get(a, 99) > score.get(b, 99) else b
            if loser in KEEP_IDS:
                loser = b if loser == a else a
            gone.add(loser)
            removed.append({"removed": loser, "kept": b if loser == a else a, "deltaE": d})
        else:
            close.append({"a": a, "b": b, "deltaE": d})
    return removed, close


def main():
    refs = json.loads((WORK / "reference.json").read_text())
    raw_config = json.loads(CONFIG.read_text())
    brand = use_brand_names(raw_config)
    config = entries(raw_config)
    original_path = ROOT / refs["original"]
    original = Image.open(original_path).convert("RGB")
    doc = json.loads(RECIPES.read_text())
    manual = [f for f in doc["filters"] if f.get("source") != "fit"]
    FITS.mkdir(parents=True, exist_ok=True)

    order = [RENAME.get(c, c) for c in refs["categoryOrder"]]
    reference_names = {norm_name(e["name"]) for e in refs["references"]} | \
                      {norm_name(e.get("ocrName") or "") for e in refs["references"]} - {""}
    jobs, cfgs = [], {}
    for e in refs["references"]:
        cfg = config.get(e["slug"])
        if cfg is None:
            sys.exit(f"no fit_config entry for '{e['slug']}' ({e['name']})")
        # Ids (and so LUT file names) are always original and never reference names.
        if not ID_RE.match(cfg["id"]):
            sys.exit(f"{e['slug']}: id '{cfg['id']}' must be 3-8 lowercase letters")
        if cfg["id"] in reference_names or any(cfg["id"] in n.split() for n in reference_names):
            sys.exit(f"{e['slug']}: id '{cfg['id']}' is a reference filter name")
        # Display names: an original one-word name; a display name the owner approved ("approvedDisplayName": true),
        # 1-3 words with digits that may equal a reference name; or a referenceName/fallbackName pair switched by
        # "useReferenceBrandNames" (see tools/naming.py).
        if "referenceName" in cfg:
            for n in (cfg["referenceName"], cfg.get("fallbackName", "")):
                if not APPROVED_RE.match(n):
                    sys.exit(f"{e['slug']}: display name '{n}' must be 1-3 words (letters/digits)")
            cfg = {**cfg, "name": display_name(cfg, brand)}
        elif cfg.get("approvedDisplayName"):
            if not APPROVED_RE.match(cfg["name"]):
                sys.exit(f"{e['slug']}: approved display name '{cfg['name']}' must be 1-3 words (letters/digits)")
        else:
            if not NAME_RE.match(cfg["name"]):
                sys.exit(f"{e['slug']}: name '{cfg['name']}' must be one word of 3-8 letters (or set approvedDisplayName)")
            if norm_name(cfg["name"]) in reference_names or any(cfg["name"].lower() in n.split() for n in reference_names):
                sys.exit(f"{e['slug']}: '{cfg['name']}' is a reference filter name (not approved)")
        cfgs[e["slug"]] = cfg
        jobs.append((e, cfg, str(original_path)))

    with ProcessPoolExecutor(max_workers=WORKERS) as pool:
        results = {slug: (r, fx, st, sec) for slug, r, fx, st, sec in pool.map(fit_job, jobs)}

    fitted, mapping = [], []
    for e in refs["references"]:
        cfg = cfgs[e["slug"]]
        recipe, effects, stats, seconds = results[e["slug"]]
        categories = [RENAME.get(c, c) for c in e["categories"]]
        names = {k: cfg[k] for k in ("referenceName", "fallbackName") if k in cfg}
        fitted.append({"id": cfg["id"], "name": cfg["name"], **names, "category": categories, "source": "fit",
                       "grade": recipe, "effects": effects, "defaultIntensity": e.get("intensity") or 1.0,
                       "_order": (min(order.index(c) for c in categories), e.get("stripIndex", 999))})
        mapping.append({"reference": e["name"], "id": cfg["id"], "name": cfg["name"], "categories": categories,
                        "defaultIntensity": e.get("intensity"), **stats, "effects": effects,
                        "screenshot": e["screenshot"], "crop": e["crop"], "seconds": seconds})
        print(f"{e['name']:<14} → {cfg['name']:<13} {'/'.join(categories):<16} {round((e.get('intensity') or 1) * 100):>3}%  "
              f"ΔE {stats['deltaE']:>5} skin {stats['deltaESkin']:>5}  bands {stats['bands']}"
              f"{'  [' + str(seconds) + ' s]' if seconds else ''}")

    fitted.sort(key=lambda f: f.pop("_order"))
    mapping.sort(key=lambda m: [f["id"] for f in fitted].index(m["id"]))

    removed, close = near_duplicates(fitted, mapping, original)
    gone = {r["removed"] for r in removed}
    fitted = [f for f in fitted if f["id"] not in gone]
    for m in mapping:
        m["removedAsDuplicateOf"] = next((r["kept"] for r in removed if r["removed"] == m["id"]), None)

    used = {c for f in fitted for c in f["category"]}
    kept_manual = [f for f in manual if any(c not in used for c in f["category"])]
    dropped_manual = [f["id"] for f in manual if f not in kept_manual]

    final = fitted + kept_manual
    errors = name_errors(final)
    ids = [f["id"] for f in final]
    if len(ids) != len(set(ids)):
        errors.append(f"duplicate ids: {sorted({i for i in ids if ids.count(i) > 1})}")
    if errors:
        sys.exit("\n".join(errors))

    used = {c for f in final for c in f["category"]}
    doc = {"categories": [c for c in order if c in used], "filters": final}
    RECIPES.write_text(json.dumps(doc, indent=1, ensure_ascii=False) + "\n")
    (WORK / "mapping.json").write_text(json.dumps(mapping, indent=2, ensure_ascii=False) + "\n")
    (WORK / "duplicates.json").write_text(json.dumps({"removed": removed, "close": close,
                                                      "droppedManual": dropped_manual}, indent=2) + "\n")
    print(f"\nnear-duplicates removed (<2): {removed or 'none'}")
    print(f"close pairs (2-3, kept): {close or 'none'}")
    print(f"hand-made dropped: {len(dropped_manual)}, kept: {[f['id'] for f in kept_manual] or 'none'}")
    print(f"{len(fitted)} fitted + {len(kept_manual)} hand-made recipes -> {RECIPES.relative_to(ROOT)}")
    for c in doc["categories"]:
        print(f"  {c:<10} {sum(c in f['category'] for f in final)}")


def norm_name(s):
    return " ".join(re.sub(r"[^a-z0-9]+", " ", s.lower()).split())


if __name__ == "__main__":
    main()
