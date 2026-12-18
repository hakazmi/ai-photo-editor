#!/usr/bin/env python3
"""Build the app catalog and the server look list from ai-photo-editor-prompts/.

    python3 tools/build_catalog.py

Inputs
  ai-photo-editor-prompts/filters/<Look>/    -> AI Effects   (type "effect")
  ai-photo-editor-prompts/templates/<Look>/  -> AI Templates (type "template")
  Each look folder may contain prompt.txt + before.jpg/after.jpg (women),
  prompt_man.txt + man_before.jpg/man_after.jpg (men), model.txt, and reference files.
  tools/look_meta.json  per look (keyed by the folder slug): optional "id" override, display title,
                        optional "titleMen" (shown when Men is selected), categories, isNew, isFeatured. Created with defaults if missing.
                        The "id" override keeps ids stable and brand-free even if folder names change.

Outputs
  Lumo/Resources/SampleLooks/<id>_<women|men>_<before|after>.jpg
      every look max 1080px (long side; never upscaled), JPEG q80, EXIF stripped.
      Images for ids that no longer exist are deleted.
  Lumo/Resources/Catalog/catalog.json   app catalog: NO prompts, model names or reference files
  server/looks.json                     backend-only: model, prompts, reference file paths

SECURITY: prompts, model names and reference files must never be written under Lumo/.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

from PIL import Image, ImageOps

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "ai-photo-editor-prompts"
SAMPLES_DIR = ROOT / "Lumo" / "Resources" / "SampleLooks"
CATALOG_PATH = ROOT / "Lumo" / "Resources" / "Catalog" / "catalog.json"
SERVER_PATH = ROOT / "server" / "looks.json"
META_PATH = ROOT / "tools" / "look_meta.json"

TYPE_DIRS = {"filters": "effect", "templates": "template"}
GENDER_FILES = {
    "women": {"prompt": "prompt.txt", "before": "before.jpg", "after": "after.jpg"},
    "men": {"prompt": "prompt_man.txt", "before": "man_before.jpg", "after": "man_after.jpg"},
}
KNOWN_FILES = {"model.txt"} | {name for files in GENDER_FILES.values() for name in files.values()}
REFERENCE_EXTS = {".jpg", ".jpeg", ".png", ".heic", ".webp", ".gif", ".mp4", ".mov", ".m4v"}
MAX_SIDE = 1080  # every look, featured or not
JPEG_QUALITY = 80

# Display-name overrides: brand names replaced with neutral ones, typos fixed.
TITLE_OVERRIDES = {
    "DIGI CAM CANON G7X": "Digicam G7",
    "DIGI CAM; NIKON COOLPIX": "Compact Cam",
    "DIGI CAM; POWERSHOT": "Point & Shoot",
    "CYBERSHOT": "Cyber Shot 2000",
    "KODAK GOLD": "Gold Film",
    "Lumicam effect": "Light & Colour",
    "GOLDEN BLACKLIGHT": "Golden Backlight",
    "BG CLEANER": "Background Clean",
    "HD REMASTER": "HD Remaster",
    "Y2K vibes": "Y2K Vibes",
    "k-pop idol": "K-pop Idol",
}

# Default id overrides written into a new look_meta.json (folder slug -> app id).
DEFAULT_ID_OVERRIDES = {
    "digi-cam-canon-g7x": "digicam-g7",
    "digi-cam-nikon-coolpix": "compact-cam",
    "digi-cam-powershot": "point-and-shoot",
    "cybershot": "cyber-shot-2000",
    "kodak-gold": "gold-film",
    "lumicam-effect": "light-and-colour",
}

CATEGORY_ORDER = ["Trending", "Party", "Glam", "Film", "Y2K", "Night", "Studio", "Travel", "Retouch"]
# Keyword -> categories, matched against the lower-cased folder name.
CATEGORY_RULES = [
    (("flash",), ["Party"]),
    (("night", "midnight", "dark", "crimson", "blacklight", "dive bar", "midnight bar"), ["Night"]),
    (("bar", "party", "k-pop", "jersey", "red flash"), ["Party"]),
    (("glam", "stardust", "glow", "pro lighting", "sunlight", "lumicam"), ["Glam"]),
    (("kodak", "film", "vintage", "photobooth", "golden hour", "sunset", "blacklight"), ["Film"]),
    (("y2k", "digi cam", "cybershot", "webcam", "coolpix", "powershot"), ["Y2K"]),
    (("glam shot", "pro lighting", "bedroom", "studio"), ["Studio"]),
    (("island", "seaside", "tokyo", "old town", "city", "country", "coffee", "matcha", "night drive"), ["Travel"]),
    (("remaster", "cleaner", "retake"), ["Retouch"]),
]
PREFERRED_FEATURED = {"effect": ["night-flash", "golden-hour"], "template": ["k-pop-idol", "glam-shot"]}
TRENDING = {"night-flash", "k-pop-idol", "jersey-flash", "y2k-vibes", "digi-cam-canon-g7x", "tokyo-flash", "retake"}


def slugify(name: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", name.lower())
    return slug.strip("-")


def default_title(folder: str) -> str:
    if folder in TITLE_OVERRIDES:
        return TITLE_OVERRIDES[folder]
    return " ".join(word.capitalize() for word in re.split(r"\s+", folder.strip()))


def default_title_plain(folder: str) -> str:
    return " ".join(word.capitalize() for word in re.split(r"\s+", folder.strip()))


def guess_categories(folder: str, look_id: str) -> list[str]:
    name = folder.lower()
    found: set[str] = set()
    for keywords, categories in CATEGORY_RULES:
        if any(keyword in name for keyword in keywords):
            found.update(categories)
    if look_id in TRENDING:
        found.add("Trending")
    if not found:
        found.add("Trending")
    return [c for c in CATEGORY_ORDER if c in found]


def scan_folders() -> list[dict]:
    looks = []
    for type_dir, look_type in TYPE_DIRS.items():
        base = SOURCE / type_dir
        if not base.is_dir():
            continue
        for folder in sorted((p for p in base.iterdir() if p.is_dir()), key=lambda p: p.name.lower()):
            looks.append({"folder": folder, "name": folder.name, "id": slugify(folder.name), "type": look_type})
    return looks


def load_or_create_meta(looks: list[dict]) -> tuple[dict, bool]:
    if META_PATH.exists():
        return json.loads(META_PATH.read_text()), False
    meta = {}
    for look_type in TYPE_DIRS.values():
        ids = [l["id"] for l in looks if l["type"] == look_type]
        featured = [i for i in PREFERRED_FEATURED[look_type] if i in ids][:2]
        featured += [i for i in ids if i not in featured][: 2 - len(featured)]
        for look in (l for l in looks if l["type"] == look_type):
            entry = {"id": DEFAULT_ID_OVERRIDES[look["id"]]} if look["id"] in DEFAULT_ID_OVERRIDES else {}
            meta[look["id"]] = entry | {
                "title": default_title(look["name"]),
                "categories": guess_categories(look["name"], look["id"]),
                "isNew": False,
                "isFeatured": look["id"] in featured,
            }
    META_PATH.write_text(json.dumps(meta, indent=2, ensure_ascii=False) + "\n")
    return meta, True


def export_sample(source: Path, destination: Path, max_side: int) -> None:
    with Image.open(source) as image:
        image = ImageOps.exif_transpose(image)  # bake orientation in, then drop EXIF
        image = image.convert("RGB")
        image.thumbnail((max_side, max_side), Image.LANCZOS)
        image.save(destination, "JPEG", quality=JPEG_QUALITY, optimize=True, progressive=True)


def main() -> int:
    if not SOURCE.is_dir():
        print(f"error: {SOURCE} not found", file=sys.stderr)
        return 1

    looks = scan_folders()
    slugs = [l["id"] for l in looks]
    duplicate_slugs = {i for i in slugs if slugs.count(i) > 1}
    if duplicate_slugs:
        print(f"error: two folders map to the same slug: {sorted(duplicate_slugs)}", file=sys.stderr)
        return 1

    meta, created_meta = load_or_create_meta(looks)

    # Resolve the app id: meta "id" override, else the folder slug. Ids must be unique.
    id_renames = []
    for look in looks:
        override = meta.get(look["id"], {}).get("id")
        look["slug"] = look["id"]
        if override and override != look["id"]:
            if slugify(override) != override:
                print(f"error: id override {override!r} for {look['id']} is not a valid slug", file=sys.stderr)
                return 1
            id_renames.append((look["id"], override))
            look["id"] = override
    ids = [l["id"] for l in looks]
    duplicates = {i for i in ids if ids.count(i) > 1}
    if duplicates:
        print(f"error: duplicate ids after overrides: {sorted(duplicates)}", file=sys.stderr)
        return 1

    SAMPLES_DIR.mkdir(parents=True, exist_ok=True)
    written_samples: set[str] = set()
    CATALOG_PATH.parent.mkdir(parents=True, exist_ok=True)
    SERVER_PATH.parent.mkdir(parents=True, exist_ok=True)

    catalog, server = [], []
    missing_prompt, missing_pair, skipped_looks, skipped_files = [], [], [], []
    missing_meta = []

    for look in looks:
        folder, look_id = look["folder"], look["id"]
        files = {p.name: p for p in folder.iterdir() if p.is_file() and not p.name.startswith(".")}

        prompts = {g: (folder / f["prompt"]).read_text().strip() if f["prompt"] in files else None
                   for g, f in GENDER_FILES.items()}
        pairs = {g: f["before"] in files and f["after"] in files for g, f in GENDER_FILES.items()}

        for gender, prompt in prompts.items():
            if prompt is None:
                missing_prompt.append(f"{look_id} ({gender})")
            if not pairs[gender]:
                missing_pair.append(f"{look_id} ({gender})")

        if not any(prompts.values()):
            skipped_looks.append(f"{look_id}: no prompt")
            continue
        if not any(pairs.values()):
            skipped_looks.append(f"{look_id}: no sample pair")
            continue

        # Both prompts -> both genders. One prompt -> available to both genders.
        genders = ["women", "men"]

        samples = {}
        for gender in genders:
            source_gender = gender if pairs[gender] else next(g for g in GENDER_FILES if pairs[g])
            names = {}
            for side in ("before", "after"):
                name = f"{look_id}_{source_gender}_{side}"
                destination = SAMPLES_DIR / f"{name}.jpg"
                if destination.name not in written_samples:
                    export_sample(files[GENDER_FILES[source_gender][side]], destination, MAX_SIDE)
                    written_samples.add(destination.name)
                names[side] = name
            samples[gender] = names

        references = []
        for name, path in sorted(files.items()):
            if name in KNOWN_FILES:
                continue
            if path.suffix.lower() in REFERENCE_EXTS:
                references.append(str(path.relative_to(ROOT)))
            else:
                skipped_files.append(str(path.relative_to(ROOT)))

        info = meta.get(look["slug"])
        if info is None:
            missing_meta.append(look["slug"])
            info = {"title": default_title(look["name"]), "categories": guess_categories(look["name"], look["slug"]),
                    "isNew": False, "isFeatured": False}

        entry = {
            "id": look_id,
            "title": info["title"],
            "type": look["type"],
            "genders": genders,
            "categories": info["categories"],
            "isNew": bool(info.get("isNew", False)),
            "isFeatured": bool(info.get("isFeatured", False)),
            "samples": samples,
        }
        if info.get("titleMen"):
            entry["titleMen"] = info["titleMen"]   # optional men's display title (gendered names)
        catalog.append(entry)
        model_file = folder / "model.txt"
        server.append({
            "id": look_id,
            "type": look["type"],
            "model": model_file.read_text().strip() if model_file.exists() else None,
            "promptWomen": prompts["women"],
            "promptMen": prompts["men"],
            "references": references,
        })

    stale = sorted(p for p in SAMPLES_DIR.glob("*.jpg") if p.name not in written_samples)
    for path in stale:
        path.unlink()

    CATALOG_PATH.write_text(json.dumps({"looks": catalog}, indent=2, ensure_ascii=False) + "\n")
    SERVER_PATH.write_text(json.dumps({"looks": server}, indent=2, ensure_ascii=False) + "\n")

    # Guard: nothing prompt-like may end up in the app catalog.
    catalog_text = CATALOG_PATH.read_text()
    for entry in server:
        for prompt in (entry["promptWomen"], entry["promptMen"]):
            if prompt and prompt[:80] in catalog_text:
                print("error: prompt text leaked into catalog.json", file=sys.stderr)
                return 1

    effects = sum(1 for l in catalog if l["type"] == "effect")
    templates = sum(1 for l in catalog if l["type"] == "template")
    size_mb = sum(p.stat().st_size for p in SAMPLES_DIR.glob("*.jpg")) / 1_000_000
    renamed = [(l["name"], meta.get(l["slug"], {}).get("title")) for l in looks
               if meta.get(l["slug"], {}).get("title") not in (None, l["name"])
               and meta.get(l["slug"], {}).get("title") != default_title_plain(l["name"])]

    print("== build_catalog report ==")
    print(f"looks: {len(catalog)}  (effects {effects}, templates {templates})")
    print(f"featured: {', '.join(l['id'] for l in catalog if l['isFeatured'])}")
    print(f"sample images: {len(list(SAMPLES_DIR.glob('*.jpg')))} files, {size_mb:.1f} MB -> {SAMPLES_DIR.relative_to(ROOT)}"
          f"  (max {MAX_SIDE}px, q{JPEG_QUALITY})")
    print(f"stale sample images deleted: {len(stale)}")
    print(f"new: {', '.join(l['id'] for l in catalog if l['isNew']) or 'none'}")
    print("id overrides (folder slug -> id):")
    for slug, new_id in id_renames:
        print(f"  {slug} -> {new_id}")
    print(f"look_meta.json: {'created with defaults' if created_meta else 'read'}")
    print(f"missing prompt: {', '.join(missing_prompt) or 'none'}")
    print(f"missing sample pair: {', '.join(missing_pair) or 'none'}")
    print(f"skipped looks: {', '.join(skipped_looks) or 'none'}")
    print(f"skipped files: {', '.join(skipped_files) or 'none'}")
    print(f"looks without meta entry: {', '.join(missing_meta) or 'none'}")
    print(f"reference files (server only): {sum(len(s['references']) for s in server)}")
    print("display renames:")
    for original, title in renamed:
        print(f"  {original!r} -> {title!r}")
    print(f"wrote {CATALOG_PATH.relative_to(ROOT)} and {SERVER_PATH.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
