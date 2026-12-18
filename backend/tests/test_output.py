"""B7: 2K output (stack OutputImageSize + per-look override), the cost at 2K, and "no re-encode": results are stored
as the provider's bytes (only EXIF/comments removed losslessly), user photos are passed through unless they need a
re-encode (rotated / too big / not JPEG)."""
import io
import zlib

import pytest
from PIL import Image

from lumo import catalog, config, db, images, jobs, worker
from lumo.providers import gemini, request as provider_request
from lumo.providers.base import ImageProvider, ProviderResult
from helpers import catalog_looks, make_user, seed_catalog, small_jpeg, upload


# ── Output size ──────────────────────────────────────────────────────────────────────────────────────────────

def test_output_size_defaults_to_2k(env):
    assert config.OUTPUT_IMAGE_SIZE == "2K"
    assert catalog.get("test-look").image_size == "2K"
    req = provider_request.build(catalog.get("test-look"), "women", small_jpeg(), 300, 400, [])
    assert gemini.body(req)["generationConfig"]["imageConfig"]["imageSize"] == "2K"


def test_stack_parameter_and_per_look_override(env, monkeypatch):
    s, _ = env
    looks = catalog_looks()
    looks[0]["output_size"] = "4K"         # test-look: override
    looks[1]["output_size"] = "8K"         # pricey: invalid override is ignored
    seed_catalog(s, looks)
    catalog.cache.clear()
    monkeypatch.setattr(config, "OUTPUT_IMAGE_SIZE", "1K")
    assert catalog.get("test-look").image_size == "4K"
    assert catalog.get("pricey").image_size == "1K", "invalid override → the stack value"
    assert catalog.get("ref-look").image_size == "1K"
    monkeypatch.setattr(config, "OUTPUT_IMAGE_SIZE", "bogus")
    catalog.cache.clear()
    assert catalog.get("ref-look").image_size == "2K", "an invalid stack value falls back to 2K"


def test_cost_at_2k():
    # With a modality breakdown: the reported image tokens.
    with_details = {"usageMetadata": {"promptTokenCount": 1200, "candidatesTokenCount": 1680, "thoughtsTokenCount": 300,
                                      "candidatesTokensDetails": [{"modality": "IMAGE", "tokenCount": 1680}]}}
    u = gemini.usage(with_details, "gemini-nano-banana-3", "2K")
    expected = (1200 * 1.5 + 300 * 7.5 + 1680 * 30) / 1e6
    assert u.est_cost_usd == pytest.approx(expected)
    assert 1680 * 30 / 1e6 == pytest.approx(0.0504), "2K image output ≈ $0.05"
    # Without a breakdown: 1,680 tokens priced as image output, the rest as text.
    no_details = {"usageMetadata": {"promptTokenCount": 1200, "candidatesTokenCount": 1800, "thoughtsTokenCount": 0}}
    u = gemini.usage(no_details, "gemini-nano-banana-2.1", "2K")
    assert u.est_cost_usd == pytest.approx((1200 * 1.5 + 120 * 7.5 + 1680 * 30) / 1e6)


# ── Lossless metadata removal ────────────────────────────────────────────────────────────────────────────────

def _jpeg_with_everything(w=600, h=800):
    """JPEG with EXIF (+GPS), an ICC profile, then hand-inserted XMP, APP11 (C2PA-like), IPTC and a comment."""
    img = Image.new("RGB", (w, h), (120, 60, 200))
    exif = Image.Exif()
    exif[0x010F] = "Cam"
    exif[0x8825] = {1: "N", 2: (37.0, 46.0, 30.0)}
    out = io.BytesIO()
    img.save(out, "JPEG", quality=95, exif=exif.tobytes(), icc_profile=b"\0" * 128)
    data = out.getvalue()
    def seg(marker, payload):
        return bytes([0xFF, marker]) + (len(payload) + 2).to_bytes(2, "big") + payload
    extra = (seg(0xE1, b"http://ns.adobe.com/xap/1.0/\0<x:xmpmeta/>") + seg(0xEB, b"JP\0\x01c2pa-manifest")
             + seg(0xED, b"Photoshop 3.0\0iptc") + seg(0xFE, b"a comment"))
    return data[:2] + extra + data[2:]


def _segments(data):
    i, found = 2, []
    while data[i] == 0xFF and data[i + 1] != 0xDA:
        length = int.from_bytes(data[i + 2:i + 4], "big")
        found.append((data[i + 1], data[i + 4:i + 2 + length][:14]))
        i += 2 + length
    return found


def _scan(data):
    return data[data.index(b"\xff\xda"):]


def test_jpeg_result_keeps_pixels_and_provenance():
    data = _jpeg_with_everything()
    clean = images.strip_metadata(data, keep_provenance=True)
    markers = [m for m, _ in _segments(clean)]
    assert _scan(clean) == _scan(data), "entropy-coded image data untouched: no re-encode"
    assert not any(m == 0xE1 and p.startswith(b"Exif") for m, p in _segments(clean)), "EXIF/GPS gone"
    assert 0xED not in markers and 0xFE not in markers, "IPTC and comments gone"
    assert 0xE2 in markers, "ICC colour profile kept"
    assert any(m == 0xE1 and p.startswith(b"http://ns.ado") for m, p in _segments(clean)), "XMP kept"
    assert 0xEB in markers, "C2PA/JUMBF kept"
    with Image.open(io.BytesIO(clean)) as a, Image.open(io.BytesIO(data)) as b:
        assert a.tobytes() == b.tobytes()


def test_jpeg_user_photo_drops_every_app_segment_but_colour():
    clean = images.strip_metadata(_jpeg_with_everything(), keep_provenance=False)
    assert {m for m, _ in _segments(clean)} <= {0xE0, 0xE2, 0xEE, 0xDB, 0xC0, 0xC4, 0xDD}


def _png_with_text(w=64, h=48):
    out = io.BytesIO()
    Image.new("RGB", (w, h), (10, 200, 30)).save(out, "PNG")
    data = out.getvalue()
    def chunk(kind, payload):
        return len(payload).to_bytes(4, "big") + kind + payload + zlib.crc32(kind + payload).to_bytes(4, "big")
    return data[:33] + chunk(b"tEXt", b"Comment\0hello") + chunk(b"tIME", b"\x07\xea\x0c\x10\x00\x00\x00") + data[33:]


def test_png_result_stays_png_without_text_chunks():
    data = _png_with_text()
    clean = images.strip_metadata(data, keep_provenance=True)
    assert clean.startswith(b"\x89PNG") and b"tEXt" not in clean and b"tIME" not in clean
    assert b"IDAT" in clean and clean.count(b"IDAT") == data.count(b"IDAT")
    with Image.open(io.BytesIO(clean)) as a, Image.open(io.BytesIO(data)) as b:
        assert a.format == "PNG" and a.tobytes() == b.tobytes()


def test_unknown_formats_and_garbage_are_left_alone():
    assert images.strip_metadata(b"RIFF....WEBP", keep_provenance=True) == b"RIFF....WEBP"
    assert images.strip_metadata(b"\xff\xd8\x00garbage", keep_provenance=True) == b"\xff\xd8\x00garbage"


# ── User photo: passed through when already clean ────────────────────────────────────────────────────────────

def test_upright_jpeg_input_is_not_reencoded():
    data = _jpeg_with_everything(900, 1200)
    clean, w, h = images.prepare_input(data)
    assert (w, h) == (900, 1200)
    assert _scan(clean) == _scan(data), "same compressed pixels (q0.92 from the app is kept)"
    with Image.open(io.BytesIO(clean)) as img:
        assert not img.getexif()


def test_rotated_or_large_input_is_reencoded_once():
    img = Image.new("RGB", (1200, 900), (1, 2, 3))
    exif = Image.Exif()
    exif[0x0112] = 6
    out = io.BytesIO()
    img.save(out, "JPEG", exif=exif.tobytes())
    clean, w, h = images.prepare_input(out.getvalue())
    assert (w, h) == (900, 1200), "rotated upright"
    big = io.BytesIO()
    Image.new("RGB", (3000, 4000)).save(big, "JPEG")
    _, w, h = images.prepare_input(big.getvalue())
    assert max(w, h) == 2048


# ── Worker stores the provider's bytes ───────────────────────────────────────────────────────────────────────

class _BytesProvider(ImageProvider):
    name = "fake"

    def __init__(self, data, mime, ext):
        self.data, self.mime, self.ext = data, mime, ext

    def generate(self, request, test_outcome=None):
        return ProviderResult(self.data, self.mime, self.ext)


@pytest.mark.parametrize("make, mime, ext", [(_png_with_text, "image/png", "png"),
                                             (_jpeg_with_everything, "image/jpeg", "jpg")])
def test_worker_saves_the_result_without_reencoding(env, monkeypatch, make, mime, ext):
    s, q = env
    data = make()
    monkeypatch.setattr(worker, "get_provider", lambda: _BytesProvider(data, mime, ext))
    u = make_user()
    job, _ = jobs.create(u, "test-look", upload(s, u), "k")
    assert worker.process(q.messages[-1]) == "done"
    key = f"results/{u.id}/{job['id']}.{ext}"
    stored, content_type = s.objects[key]
    assert stored == images.strip_metadata(data, keep_provenance=True), "only lossless metadata removal"
    assert content_type == mime
    with Image.open(io.BytesIO(stored)) as a, Image.open(io.BytesIO(data)) as b:
        assert a.format == b.format and a.tobytes() == b.tobytes()
        size = a.size
    with db.conn().cursor() as cur:
        cur.execute("select result_width, result_height, result_bytes from app.jobs where id = %s", (job["id"],))
        row = cur.fetchone()
    assert (row["result_width"], row["result_height"], row["result_bytes"]) == (*size, len(stored))
