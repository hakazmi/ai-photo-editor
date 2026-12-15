"""Image re-encoding: upright (EXIF orientation applied), every EXIF/GPS/metadata field dropped, long edge ≤ 2048."""
from __future__ import annotations

import io

from PIL import Image, ImageOps

MAX_EDGE = 2048


class BadImage(Exception):
    pass


def reencode(data: bytes, max_edge: int = MAX_EDGE, quality: int = 90) -> tuple[bytes, int, int]:
    """JPEG bytes without metadata, plus width and height."""
    try:
        with Image.open(io.BytesIO(data)) as img:
            img = ImageOps.exif_transpose(img)
            img = img.convert("RGB")
            img.thumbnail((max_edge, max_edge), Image.LANCZOS)
            clean = Image.new("RGB", img.size)
            clean.paste(img)   # a fresh image carries no info/exif/icc from the source
            out = io.BytesIO()
            clean.save(out, format="JPEG", quality=quality, optimize=True)
            return out.getvalue(), clean.width, clean.height
    except Exception as e:
        raise BadImage(type(e).__name__) from None
