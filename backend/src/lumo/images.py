"""User photos: `prepare_input` (lossless metadata removal when the photo is already an upright JPEG ≤ 2048 px,
otherwise one re-encode at q92) and `reencode`. Results: `strip_metadata(keep_provenance=True)` only — a result is
never re-encoded."""
from __future__ import annotations

import io

from PIL import Image, ImageOps

MAX_EDGE = 2048


class BadImage(Exception):
    pass


def reencode(data: bytes, max_edge: int = MAX_EDGE, quality: int = 92) -> tuple[bytes, int, int]:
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


# ── Lossless metadata removal (no pixel re-encode) ───────────────────────────────────────────────────────────

JPEG_ICC = 0xE2      # APP2 ICC_PROFILE: colour, kept
JPEG_ADOBE = 0xEE    # APP14 Adobe: colour transform needed to decode some JPEGs, kept
PNG_DROP = {b"eXIf", b"tEXt", b"zTXt", b"tIME"}


def strip_metadata(data: bytes, keep_provenance: bool) -> bytes:
    """Removes metadata segments from JPEG/PNG bytes WITHOUT decoding or re-encoding pixels; other formats come back
    unchanged. JPEG: EXIF (incl. GPS), IPTC/Photoshop and comments always go; with `keep_provenance` the XMP and
    C2PA/JUMBF (APP11) segments stay (a generated image's "made by AI" markers), without it every APP segment except
    JFIF, ICC and Adobe goes. PNG: eXIf, tEXt, zTXt and tIME chunks go (iTXt XMP and caBX provenance stay).
    Returns the input unchanged if the bytes don't parse."""
    try:
        if data[:2] == b"\xff\xd8":
            return _strip_jpeg(data, keep_provenance)
        if data[:8] == b"\x89PNG\r\n\x1a\n":
            return _strip_png(data)
    except Exception:   # noqa: BLE001 - malformed: leave it alone
        return data
    return data


def _strip_jpeg(data: bytes, keep_provenance: bool) -> bytes:
    out = bytearray(b"\xff\xd8")
    i = 2
    while i < len(data):
        if data[i] != 0xFF:
            raise ValueError("bad marker")
        marker = data[i + 1]
        if marker == 0xD9:                       # EOI
            out += data[i:i + 2]
            return bytes(out)
        if marker == 0xDA or 0xD0 <= marker <= 0xD7 or marker == 0x01:   # SOS: entropy data follows, copy the rest
            out += data[i:]
            return bytes(out)
        length = int.from_bytes(data[i + 2:i + 4], "big")
        segment = data[i:i + 2 + length]
        payload = data[i + 4:i + 2 + length]
        if not _drop_jpeg_segment(marker, payload, keep_provenance):
            out += segment
        i += 2 + length
    raise ValueError("no image data")


def _drop_jpeg_segment(marker: int, payload: bytes, keep_provenance: bool) -> bool:
    if marker == 0xFE:                           # COM
        return True
    if marker == 0xE1:                           # APP1: EXIF or XMP
        if payload.startswith(b"Exif\x00"):
            return True
        return not keep_provenance               # XMP: provenance for results, dropped for user photos
    if marker == 0xED:                           # APP13: IPTC / Photoshop
        return True
    if 0xE0 <= marker <= 0xEF:
        if marker in (0xE0, JPEG_ICC, JPEG_ADOBE):
            return False
        if marker == 0xEB and keep_provenance:   # APP11: JUMBF / C2PA
            return False
        return True
    return False


def _strip_png(data: bytes) -> bytes:
    out = bytearray(data[:8])
    i = 8
    while i < len(data):
        length = int.from_bytes(data[i:i + 4], "big")
        kind = data[i + 4:i + 8]
        chunk = data[i:i + 12 + length]
        if kind not in PNG_DROP:
            out += chunk
        i += 12 + length
        if kind == b"IEND":
            break
    return bytes(out)


def size_of(data: bytes) -> tuple[int | None, int | None]:
    try:
        with Image.open(io.BytesIO(data)) as img:
            return img.width, img.height
    except Exception:   # noqa: BLE001
        return None, None


def prepare_input(data: bytes, max_edge: int = MAX_EDGE, quality: int = 92) -> tuple[bytes, int, int]:
    """The user photo for the provider. Already upright JPEG ≤ `max_edge` (what the app uploads): metadata removed
    losslessly, NOT re-encoded. Anything else (rotated, larger, PNG/HEIC): re-encoded once at q92 (`reencode`)."""
    try:
        with Image.open(io.BytesIO(data)) as img:
            orientation = img.getexif().get(0x0112, 1)
            ok = img.format == "JPEG" and orientation == 1 and max(img.size) <= max_edge and img.mode in ("RGB", "L")
            size = img.size
    except Exception as e:
        raise BadImage(type(e).__name__) from None
    if ok:
        clean = strip_metadata(data, keep_provenance=False)
        try:
            with Image.open(io.BytesIO(clean)) as check:
                check.load()
            return clean, size[0], size[1]
        except Exception:   # noqa: BLE001 - fall back to a re-encode
            pass
    return reencode(data, max_edge, quality)
