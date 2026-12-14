"""Filter display names and the brand-name switch (tooling only; shared by fit_filters.py and build_luts.py).

local-filters/fit_config.json has a top-level "useReferenceBrandNames". Entries with "referenceName" + "fallbackName"
show the reference name (may contain brand words) when the flag is true, else the brand-free fallback.
Switching = edit the flag, run `python3 tools/build_luts.py`, rebuild the app (no refit).

Rules (always): ids are 3-8 lowercase letters, never a brand word or a reference name/word (ids are also the LUT
file names). Display names never contain a brand word, except a referenceName while the flag is on. No two
display names are equal ignoring case, in either flag state.
"""
from __future__ import annotations

import json
import re
from pathlib import Path

from grade import BANNED

ROOT = Path(__file__).resolve().parent.parent
CONFIG = ROOT / "local-filters" / "fit_config.json"
FLAG = "useReferenceBrandNames"
ID_RE = re.compile(r"^([a-z]{3,8}|lut-[a-z0-9-]+)$")   # fitted ids; imported .cube LUTs get lut-<stem>


def use_brand_names(config: dict | None = None) -> bool:
    """The switch; false (brand-free) when the config isn't available."""
    if config is None:
        if not CONFIG.exists():
            return False
        config = json.loads(CONFIG.read_text())
    return bool(config.get(FLAG, False))


def entries(config: dict) -> dict:
    """slug -> entry, without top-level settings."""
    return {k: v for k, v in config.items() if isinstance(v, dict)}


def display_name(f: dict, brand: bool) -> str:
    if "referenceName" in f:
        return f["referenceName"] if brand else f["fallbackName"]
    return f["name"]


def brand_words(text: str) -> list[str]:
    t = text.lower()
    return [w for w in BANNED if w in t]


def name_errors(filters: list[dict]) -> list[str]:
    """Checks ids and display names in BOTH flag states (each filter: id, name, optional referenceName/fallbackName)."""
    errors = []
    for f in filters:
        if not ID_RE.match(f["id"]):
            errors.append(f"{f['id']}: id must be 3-8 lowercase letters")
        if brand_words(f["id"]):
            errors.append(f"{f['id']}: brand word {brand_words(f['id'])} in id")
        if "referenceName" in f and "fallbackName" not in f:
            errors.append(f"{f['id']}: referenceName without fallbackName")
        if brand_words(display_name(f, False)):
            errors.append(f"{f['id']}: brand word {brand_words(display_name(f, False))} in '{display_name(f, False)}'")
    for brand in (True, False):
        names = [display_name(f, brand).casefold() for f in filters]
        dupes = sorted({n for n in names if names.count(n) > 1})
        if dupes:
            errors.append(f"duplicate display names ({'brand' if brand else 'brand-free'}): {dupes}")
    return errors
