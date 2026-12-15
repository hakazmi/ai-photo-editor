"""Look data from `lookdata/looks.json` (copied from server/looks.json into the deployed package at build time; never
in git, never logged, never returned by an endpoint). Only ids/costs are used by the API; prompts only by Gemini."""
from __future__ import annotations

import functools
import json
import os
from dataclasses import dataclass

LOOKDATA_DIR = os.environ.get("LOOKDATA_DIR", os.path.join(os.path.dirname(__file__), "..", "lookdata"))
DEFAULT_MODEL = "gemini-2.5-flash-image"
# looks.json names models by label ("nano banana 2.1"); map labels to Gemini model ids here. Unknown → default.
MODEL_IDS: dict[str, str] = {}


@dataclass(frozen=True)
class Look:
    id: str
    cost: int
    model_label: str
    prompts: dict          # {"women": str, "men": str}
    references: tuple      # paths relative to LOOKDATA_DIR

    @property
    def model(self) -> str:
        label = self.model_label or ""
        if label.startswith("gemini-"):
            return label
        return MODEL_IDS.get(label, DEFAULT_MODEL)

    def prompt(self, gender: str) -> str:
        return self.prompts.get(gender) or self.prompts.get("women") or ""

    def __repr__(self) -> str:   # never print prompts
        return f"Look(id={self.id!r}, cost={self.cost})"


@functools.cache
def all_looks() -> dict[str, Look]:
    path = os.path.join(LOOKDATA_DIR, "looks.json")
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    looks = {}
    for raw in data.get("looks", []):
        looks[raw["id"]] = Look(
            id=raw["id"],
            cost=max(int(raw.get("cost", 1)), 0),
            model_label=raw.get("model", ""),
            prompts={"women": raw.get("promptWomen", ""), "men": raw.get("promptMen", "")},
            references=tuple(raw.get("references", [])),
        )
    return looks


def get(look_id: str) -> Look | None:
    return all_looks().get(look_id)
