"""The one provider request the worker builds for a job; FakeProvider and GeminiProvider get the same object.

Image order (matches how the prompts number their images: "image 1" / "first image" is the person's photo,
"image 2" / "second image" is the reference): the user's photo first, then the look's reference image(s) for that
gender, then the prompt for that gender. Output: the look's image size (stack OutputImageSize, default 2K, or the
look's output_size) at the supported aspect ratio closest to
the user's photo."""
from __future__ import annotations

import hashlib
import io
import math
from dataclasses import dataclass, field

# Aspect ratios the image model accepts (width:height).
SUPPORTED_RATIOS = ["1:1", "2:3", "3:2", "3:4", "4:3", "4:5", "5:4", "9:16", "16:9", "21:9"]


@dataclass(frozen=True)
class ImagePart:
    role: str            # "photo" | "reference"
    data: bytes = field(repr=False)
    mime_type: str = "image/jpeg"


@dataclass(frozen=True)
class ProviderRequest:
    model_id: str
    images: tuple                        # ImagePart, in send order
    prompt: str = field(repr=False)
    image_size: str = "2K"
    aspect_ratio: str = "1:1"

    def shape(self) -> dict:
        """What tests may see (TestMode): no prompt text, no image bytes."""
        return {
            "model_id": self.model_id,
            "prompt_length": len(self.prompt),
            "prompt_hash": hashlib.sha256(self.prompt.encode("utf-8")).hexdigest()[:8],
            "image_count": len(self.images),
            "images": [{"role": p.role, "bytes": len(p.data), **_dimensions(p.data)} for p in self.images],
            "image_size": self.image_size,
            "aspect_ratio": self.aspect_ratio,
        }


def closest_ratio(width: int, height: int) -> str:
    """The supported ratio closest to width:height (compared on a log scale, so 2:1 and 1:2 are equally far)."""
    if width <= 0 or height <= 0:
        return "1:1"
    target = math.log(width / height)

    def distance(ratio: str) -> float:
        w, h = (int(x) for x in ratio.split(":"))
        return abs(math.log(w / h) - target)
    return min(SUPPORTED_RATIOS, key=distance)


def build(look, gender: str, photo: bytes, width: int, height: int, references: list[bytes]) -> ProviderRequest:
    """`photo`: the re-encoded user photo; `references`: the look's reference images for `gender`, in catalog order."""
    images = (ImagePart("photo", photo),) + tuple(ImagePart("reference", r) for r in references)
    return ProviderRequest(model_id=look.model_id, images=images, prompt=look.prompt(gender),
                           image_size=look.image_size, aspect_ratio=closest_ratio(width, height))


def _dimensions(data: bytes) -> dict:
    try:
        from PIL import Image

        with Image.open(io.BytesIO(data)) as img:
            return {"width": img.width, "height": img.height}
    except Exception:   # noqa: BLE001
        return {}
