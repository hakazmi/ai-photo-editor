#!/usr/bin/env python3
"""Look catalog pipeline (backend side) for the AI looks in `ai-photo-editor-prompts/` (git-ignored master copy).

  python3 scripts/catalog/build_catalog.py report     inventory + validation table; exits 1 on errors or unclear
                                                      reference images
  python3 scripts/catalog/build_catalog.py build      validate, then write server/catalog-build/ (git-ignored):
                                                      catalog.json (worker), index.json (API), references/<sha256>.jpg
  scripts/catalog/sync_catalog.sh                     validate → build → upload to the media bucket's catalog/

SECURITY: prompt text is read only to validate it. It is never printed, logged or written outside the catalog
output: reports show a look's prompts by length and a short hash only. Nothing here goes into the iOS app.
"""
from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "ai-photo-editor-prompts"
KINDS = {"filters": "effect", "templates": "template"}
IDS_PATH = Path(__file__).with_name("look_ids.json")
OVERRIDES_PATH = Path(__file__).with_name("reference_overrides.json")
OUTPUT_SIZES_PATH = Path(__file__).with_name("output_sizes.json")   # optional: look id → "512" | "1K" | "2K" | "4K"
IMAGE_SIZES = ("512", "1K", "2K", "4K")
OUT = ROOT / "server" / "catalog-build"
SCHEMA_VERSION = 1
COST = 1
MAX_EDGE = 2048
APP_CATALOG = ROOT / "Lumo" / "Resources" / "Catalog" / "catalog.json"
SERVER_LOOKS = ROOT / "server" / "looks.json"
META_PATH = ROOT / "tools" / "look_meta.json"

PROMPT_FILES = {"women": "prompt.txt", "men": "prompt_man.txt"}
PREVIEWS = ["before.jpg", "after.jpg", "man_before.jpg", "man_after.jpg"]
KNOWN = set(PROMPT_FILES.values()) | set(PREVIEWS) | {"model.txt"}
IMAGE_EXT = {".jpg", ".jpeg", ".png", ".heic", ".webp"}

MODELS = {"nanobanana21": "gemini-nano-banana-2.1", "nanobanana3": "gemini-nano-banana-3"}
MEN_WORDS = re.compile(r"(^|[^a-z])(man|men|male|boy|guy)([^a-z]|$)")
WOMEN_WORDS = re.compile(r"(^|[^a-z])(woman|women|female|girl|lady)([^a-z]|$)")


def normalize_model(raw: str) -> str | None:
    """"Nano Banana 2.1" → gemini-nano-banana-2.1, "Nano Banana 3" → gemini-nano-banana-3 (case, spaces, dashes and
    dots ignored). None for anything else."""
    key = re.sub(r"[\s\-_.]+", "", raw.strip().lower())
    return MODELS.get(key)


def reference_gender(name: str) -> str:
    """women | men | shared | unclear, from the file name only. A gender word decides it; a name with neither
    (e.g. "reference image.jpg") is unclear: the person decides."""
    stem = Path(name).stem.lower()
    men, women = bool(MEN_WORDS.search(stem)), bool(WOMEN_WORDS.search(stem))
    if men and not women:
        return "men"
    if women and not men:
        return "women"
    if re.search(r"(^|[^a-z])(both|shared|all|unisex)([^a-z]|$)", stem):
        return "shared"
    return "unclear"


def output_sizes() -> dict[str, str]:
    """Per-look output size overrides (most looks use the stack's OutputImageSize, default 2K)."""
    data = json.loads(OUTPUT_SIZES_PATH.read_text()) if OUTPUT_SIZES_PATH.exists() else {}
    sizes = {k: v for k, v in data.items() if not k.startswith("_")}
    bad = {k: v for k, v in sizes.items() if v not in IMAGE_SIZES}
    if bad:
        raise SystemExit(f"output_sizes.json: unknown sizes {bad} (allowed: {IMAGE_SIZES})")
    return sizes


def overrides() -> dict[str, str]:
    data = json.loads(OVERRIDES_PATH.read_text()) if OVERRIDES_PATH.exists() else {}
    return {k: v for k, v in data.items() if not k.startswith("_")}


def slugify(name: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")


def short_hash(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:8]


def default_ids() -> dict[str, str]:
    """folder name → app look id, the way tools/build_catalog.py does it (slug + tools/look_meta.json "id")."""
    meta = json.loads(META_PATH.read_text()) if META_PATH.exists() else {}
    ids = {}
    for kind_dir in KINDS:
        for folder in sorted((SOURCE / kind_dir).iterdir()):
            if folder.is_dir():
                slug = slugify(folder.name)
                ids[f"{kind_dir}/{folder.name}"] = meta.get(slug, {}).get("id", slug)
    return ids


def load_ids() -> dict[str, str]:
    """The explicit mapping (created once from the current ids; edit by hand, never rename folders)."""
    if not IDS_PATH.exists():
        IDS_PATH.write_text(json.dumps(default_ids(), indent=2, ensure_ascii=False) + "\n")
    return json.loads(IDS_PATH.read_text())


def image_info(path: Path) -> dict:
    from PIL import Image

    info = {"name": path.name, "bytes": path.stat().st_size}
    try:
        with Image.open(path) as img:
            info |= {"width": img.width, "height": img.height, "format": img.format}
    except Exception as e:   # noqa: BLE001
        info["error"] = type(e).__name__
    return info


def prompt_mentions_reference(text: str) -> bool:
    """Whether a prompt talks about a second / reference image (checked locally, never printed)."""
    t = text.lower()
    return any(k in t for k in ("reference", "second image", "image 2", "2nd image", "other image", "both images",
                                 "first image", "image 1"))


def inventory(source: Path | None = None) -> list[dict]:
    source = source or SOURCE
    ids = load_ids() if source == SOURCE else {}
    decided = overrides() if source == SOURCE else {}
    looks = []
    for kind_dir, kind in KINDS.items():
        for folder in sorted(p for p in (source / kind_dir).iterdir() if p.is_dir()):
            key = f"{kind_dir}/{folder.name}"
            files = {p.name: p for p in folder.iterdir() if p.is_file() and not p.name.startswith(".")}
            model_raw = files["model.txt"].read_text(encoding="utf-8").strip() if "model.txt" in files else None
            prompts = {}
            for gender, name in PROMPT_FILES.items():
                text = files[name].read_text(encoding="utf-8").strip() if name in files else ""
                prompts[gender] = {"present": bool(text), "length": len(text), "hash": short_hash(text) if text else None,
                                   "mentions_reference": prompt_mentions_reference(text) if text else False}
            extras = [n for n in files if n not in KNOWN]
            references = []
            for name in sorted(extras):
                if Path(name).suffix.lower() in IMAGE_EXT:
                    gender = decided.get(f"{key}/{name}") or reference_gender(name)
                    references.append(image_info(files[name]) | {"gender": gender, "path": files[name]})
            looks.append({
                "folder": key, "id": ids.get(key, slugify(folder.name)), "kind": kind,
                "model_raw": model_raw, "model_id": normalize_model(model_raw) if model_raw else None,
                "prompts": prompts,
                "previews_missing": [p for p in PREVIEWS if p not in files],
                "references": references,
                "other_files": [n for n in extras if Path(n).suffix.lower() not in IMAGE_EXT],
            })
    return looks


def report_quiet() -> int:
    """The report's verdict without printing anything (1 = errors or unclear references)."""
    import contextlib
    import io

    with contextlib.redirect_stdout(io.StringIO()):
        return report()


def report() -> int:
    looks = inventory()
    app_ids = {l["id"] for l in json.loads(APP_CATALOG.read_text())["looks"]}
    server_ids = ({l["id"] for l in json.loads(SERVER_LOOKS.read_text())["looks"]} if SERVER_LOOKS.exists() else set())
    errors, unclear = [], []
    print("| look id | kind | model.txt → model id | women prompt | men prompt | previews | references |")
    print("|---|---|---|---|---|---|---|")
    for l in looks:
        p = l["prompts"]
        def pr(g):
            return (f"{p[g]['length']} ch #{p[g]['hash']}" + (" (ref)" if p[g]["mentions_reference"] else "")
                    if p[g]["present"] else "**missing**")
        refs = ", ".join(f"`{r['name']}` {r.get('width')}×{r.get('height')} {r['bytes'] // 1024} KB → {r['gender']}"
                         for r in l["references"]) or "—"
        model = f"`{l['model_raw']}` → {l['model_id'] or '**not recognised**'}"
        print(f"| {l['id']} | {l['kind']} | {model} | {pr('women')} | {pr('men')} | "
              f"{'all 4' if not l['previews_missing'] else 'missing ' + ', '.join(l['previews_missing'])} | {refs} |")
        if not l["model_id"]:
            errors.append(f"{l['id']}: model.txt `{l['model_raw']}` is not a known model")
        for g in ("women", "men"):
            if not p[g]["present"]:
                errors.append(f"{l['id']}: no {g} prompt")
        if l["previews_missing"]:
            errors.append(f"{l['id']}: missing previews {l['previews_missing']}")
        for r in l["references"]:
            if r["gender"] == "unclear":
                unclear.append(f"{l['id']}: `{r['name']}`")
            if "error" in r:
                errors.append(f"{l['id']}: `{r['name']}` can't be read ({r['error']})")
        if l["other_files"]:
            errors.append(f"{l['id']}: unexpected files {l['other_files']}")
    ids = [l["id"] for l in looks]
    counts = {}
    for l in looks:
        counts[l["model_id"] or "unrecognised"] = counts.get(l["model_id"] or "unrecognised", 0) + 1
    print()
    print(f"Looks: {len(looks)} ({sum(l['kind'] == 'effect' for l in looks)} effects, "
          f"{sum(l['kind'] == 'template' for l in looks)} templates)")
    print("Models: " + ", ".join(f"{k}: {v}" for k, v in sorted(counts.items())))
    print(f"Looks with reference images: {sum(bool(l['references']) for l in looks)}")
    print(f"Duplicate ids: {sorted({i for i in ids if ids.count(i) > 1}) or 'none'}")
    print(f"Folders with no app look id: {sorted(l['folder'] for l in looks if l['id'] not in app_ids) or 'none'}")
    print(f"App look ids with no folder: {sorted(app_ids - set(ids)) or 'none'}")
    print(f"server/looks.json ids not in the folders: {sorted(server_ids - set(ids)) or 'none'}")
    print(f"Errors: {len(errors)}")
    for e in errors:
        print(f"  - {e}")
    print(f"Unclear reference images: {len(unclear)}")
    for u in unclear:
        print(f"  - {u}")
    return 1 if errors or unclear else 0


def reencode(path: Path) -> bytes:
    """JPEG, upright, ≤ 2048 px long side, no metadata (a fresh image carries no EXIF/ICC/XMP)."""
    import io

    from PIL import Image, ImageOps

    with Image.open(path) as img:
        img = ImageOps.exif_transpose(img).convert("RGB")
        img.thumbnail((MAX_EDGE, MAX_EDGE), Image.LANCZOS)
        clean = Image.new("RGB", img.size)
        clean.paste(img)
        out = io.BytesIO()
        clean.save(out, format="JPEG", quality=90, optimize=True)
        return out.getvalue()


def build(source: Path | None = None, out: Path | None = None, now: str | None = None) -> dict:
    """Writes catalog.json + index.json + references/ and returns a summary (counts and sizes only)."""
    import datetime
    import shutil

    looks = inventory(source)
    problems = [l["id"] for l in looks if not l["model_id"] or any(r["gender"] == "unclear" for r in l["references"])
                or not (l["prompts"]["women"]["present"] or l["prompts"]["men"]["present"])]
    if problems:
        raise SystemExit(f"build: fix these looks first (run `report`): {problems}")
    sizes = output_sizes() if source is None else {}
    out = out or OUT
    if out.exists():
        shutil.rmtree(out)
    (out / "references").mkdir(parents=True)
    entries, ref_bytes = [], 0
    for l in looks:
        refs = {"women": [], "men": []}
        for r in l["references"]:
            data = reencode(r["path"])
            key = f"catalog/references/{hashlib.sha256(data).hexdigest()}.jpg"
            path = out / "references" / Path(key).name
            if not path.exists():
                path.write_bytes(data)
                ref_bytes += len(data)
            for g in (["women", "men"] if r["gender"] == "shared" else [r["gender"]]):
                refs[g].append(key)
        folder = (source or SOURCE) / l["folder"]
        prompts = {g: ((folder / f).read_text(encoding="utf-8").strip() if (folder / f).exists() else "")
                   for g, f in PROMPT_FILES.items()}
        genders = [g for g in ("women", "men") if prompts[g]]
        entry = {"id": l["id"], "kind": l["kind"], "model_id": l["model_id"], "genders": genders,
                 "prompts": prompts, "references": refs, "cost": COST}
        if l["id"] in sizes:
            entry["output_size"] = sizes[l["id"]]
        entries.append(entry)
    body = json.dumps(entries, sort_keys=True, ensure_ascii=False).encode()
    generated = now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    version = generated.replace("-", "").replace(":", "").replace("T", "-").rstrip("Z") + "-" + \
        hashlib.sha256(body).hexdigest()[:8]
    catalog = {"schema_version": SCHEMA_VERSION, "version": version, "generated_at": generated, "looks": entries}
    index = {"schema_version": SCHEMA_VERSION, "version": version, "generated_at": generated,
             "looks": [{k: e[k] for k in ("id", "kind", "genders", "cost")} for e in entries]}
    (out / "catalog.json").write_text(json.dumps(catalog, indent=1, ensure_ascii=False) + "\n")
    (out / "index.json").write_text(json.dumps(index, indent=1) + "\n")
    return {"version": version, "looks": len(entries),
            "models": {m: sum(e["model_id"] == m for e in entries) for m in sorted({e["model_id"] for e in entries})},
            "looks_with_references": sum(bool(e["references"]["women"] or e["references"]["men"]) for e in entries),
            "reference_files": len(list((out / "references").iterdir())), "reference_bytes": ref_bytes,
            "catalog_bytes": (out / "catalog.json").stat().st_size, "index_bytes": (out / "index.json").stat().st_size}


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else "report"
    if command == "report":
        sys.exit(report())
    if command == "build":
        if report_quiet():
            sys.exit("build: the report has errors or unclear references; run `report`")
        print(json.dumps(build()))
        sys.exit(0)
    sys.exit("usage: build_catalog.py report | build")
