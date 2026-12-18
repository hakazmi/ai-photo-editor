"""Testing-phase provider: receives the same `ProviderRequest` Gemini would, keeps its shape (`last_shape`; the worker
saves it on the job), waits 2 s and returns a Pillow gradient with "TEST" at the requested aspect ratio. Token usage
is zero. With TEST_MODE a staging-only hook (`test_outcome`) can make it fail or return a safety block."""
from __future__ import annotations

import io
import time

from PIL import Image, ImageChops, ImageDraw, ImageFont

from .. import config
from .base import Blocked, ImageProvider, ProviderFailed, ProviderResult, Retryable

DELAY_SECONDS = 2.0


class FakeProvider(ImageProvider):
    name = "fake"

    def __init__(self, delay: float | None = None):
        self.delay = DELAY_SECONDS if delay is None else delay
        self.last_shape: dict | None = None

    def generate(self, request, test_outcome=None) -> ProviderResult:
        self.last_shape = request.shape()
        time.sleep(self.delay)
        if config.TEST_MODE and test_outcome:
            if test_outcome == "blocked":
                raise Blocked("test hook: safety block")
            if test_outcome == "fail":
                raise ProviderFailed("test hook: provider failure")
            if test_outcome == "retry":
                raise Retryable("test hook: retryable failure")
        w, h = (int(x) for x in request.aspect_ratio.split(":"))
        edge = LONG_EDGE.get(request.image_size, 2048)
        return ProviderResult(render(request.model_id, w * 100, h * 100, edge), "image/jpeg", "jpg")


LONG_EDGE = {"512": 512, "1K": 1024, "2K": 2048, "4K": 4096}


def render(label: str, width: int, height: int, edge: int = 2048) -> bytes:
    """A gradient at the given aspect ratio (long edge from the requested size, 2K = 2048) with "TEST" and a label."""
    scale = edge / max(width, height, 1)
    w, h = max(int(width * scale), 1), max(int(height * scale), 1)
    vertical = Image.linear_gradient("L").resize((w, h))                    # 0 at the top → 255 at the bottom
    horizontal = Image.linear_gradient("L").rotate(90).resize((w, h))       # left ↔ right
    img = Image.merge("RGB", (horizontal, vertical.point(lambda v: 120 + v * 100 // 255), ImageChops.invert(vertical)))
    draw = ImageDraw.Draw(img)
    font = _font(max(w // 6, 24))
    small = _font(max(w // 16, 14))
    draw.text((w / 2, h / 2), "TEST", fill="white", font=font, anchor="mm")
    draw.text((w / 2, h / 2 + font.size), label, fill="white", font=small, anchor="mm")
    out = io.BytesIO()
    img.save(out, format="JPEG", quality=85)
    return out.getvalue()


def _font(size: int):
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()
