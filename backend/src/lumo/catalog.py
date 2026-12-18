"""The look catalog, from the media bucket's `catalog/` prefix (uploaded by scripts/catalog/sync_catalog.sh, never in git
or the Lambda package). Cached per container for 5 minutes.

- `catalog/index.json`: ids, kinds, genders available, cost. The ONLY catalog object the API role may read
  (`POST /v1/jobs` checks, `GET /v1/looks`).
- `catalog/catalog.json`: + model ids, prompts and reference image keys. Worker only (IAM).
- `catalog/references/<sha256>.jpg`: reference images (worker only).
Prompts are never logged: `Look.__repr__` shows the id only."""
from __future__ import annotations

import json
import threading
import time
from dataclasses import dataclass, field

from . import config
from .storage import storage

INDEX_KEY = "catalog/index.json"
CATALOG_KEY = "catalog/catalog.json"
CACHE_SECONDS = 300
GENDERS = ("women", "men")


@dataclass(frozen=True)
class LookInfo:
    """What the API may know about a look."""
    id: str
    kind: str
    genders: tuple
    cost: int


@dataclass(frozen=True)
class Look:
    """The full look (worker only)."""
    id: str
    kind: str
    model_id: str
    cost: int
    image_size: str
    prompts: dict = field(repr=False)        # {"women": str, "men": str}
    references: dict = field(repr=False)     # {"women": [s3 key], "men": [s3 key]}

    @property
    def genders(self) -> tuple:
        return tuple(g for g in GENDERS if self.prompts.get(g))

    def prompt(self, gender: str) -> str:
        return self.prompts.get(gender) or ""

    def reference_keys(self, gender: str) -> list[str]:
        return list(self.references.get(gender) or [])

    def __repr__(self) -> str:   # never print prompts
        return f"Look(id={self.id!r}, model={self.model_id!r}, cost={self.cost})"


class _Cache:
    def __init__(self):
        self.lock = threading.Lock()
        self.entries: dict[str, tuple[float, object]] = {}
        self.clock = time.monotonic

    def get(self, key: str, load):
        now = self.clock()
        with self.lock:
            hit = self.entries.get(key)
            if hit and now - hit[0] < CACHE_SECONDS:
                return hit[1]
        value = load()
        with self.lock:
            self.entries[key] = (now, value)
        return value

    def clear(self):
        with self.lock:
            self.entries.clear()


cache = _Cache()


def _read_json(key: str) -> dict:
    return json.loads(storage().get(key))


def index() -> dict[str, LookInfo]:
    def load():
        data = _read_json(INDEX_KEY)
        return {l["id"]: LookInfo(l["id"], l["kind"], tuple(l["genders"]), int(l.get("cost", 1))) for l in data["looks"]}
    return cache.get(INDEX_KEY, load)


def info(look_id: str) -> LookInfo | None:
    return index().get(look_id)


def full() -> dict[str, Look]:
    def load():
        data = _read_json(CATALOG_KEY)
        return {l["id"]: Look(id=l["id"], kind=l["kind"], model_id=l["model_id"], cost=int(l.get("cost", 1)),
                              image_size=output_size(l),
                              prompts=l["prompts"], references=l.get("references") or {}) for l in data["looks"]}
    return cache.get(CATALOG_KEY, load)


def output_size(entry: dict) -> str:
    """The look's `output_size` override if it's a valid size, else the stack's `OutputImageSize` (default 2K)."""
    override = entry.get("output_size")
    if override in config.IMAGE_SIZES:
        return override
    return config.OUTPUT_IMAGE_SIZE if config.OUTPUT_IMAGE_SIZE in config.IMAGE_SIZES else "2K"


def get(look_id: str) -> Look | None:
    return full().get(look_id)


def version() -> str | None:
    """The catalog version the worker last loaded (for logs)."""
    return cache.get("version", lambda: _read_json(INDEX_KEY).get("version"))


def reference(key: str) -> bytes:
    """A reference image's bytes (cached with the catalog; content-addressed, so a key never changes)."""
    return cache.get(key, lambda: storage().get(key))
