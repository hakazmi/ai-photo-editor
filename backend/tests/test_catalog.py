"""B5 look catalog: the build script (model normalisation, folder → id mapping, reference gender, build output), the
S3 catalog cache, request building (photo → references → prompt, gender, aspect ratio), unknown_look,
gender_unavailable, /v1/looks, the TestMode request shape and the Gemini request body."""
import hashlib
import io
import json
import pathlib
import sys

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from lumo import api, auth, catalog, db, jobs, worker
from lumo.errors import APIError
from lumo.providers import gemini, request as provider_request
from helpers import REF_KEY, catalog_looks, make_user, seed_catalog, small_jpeg, upload

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts" / "catalog"))
import build_catalog  # noqa: E402


# ── Build script ─────────────────────────────────────────────────────────────────────────────────────────────

@pytest.mark.parametrize("raw, expected", [
    ("Nano Banana 2.1", "gemini-nano-banana-2.1"), ("nano banana 2.1", "gemini-nano-banana-2.1"),
    ("NANO-BANANA-2.1\n", "gemini-nano-banana-2.1"), ("nano_banana 2-1", "gemini-nano-banana-2.1"),
    ("Nano Banana 3", "gemini-nano-banana-3"), (" nanobanana3 ", "gemini-nano-banana-3"),
    ("Nano Banana 2", None), ("nano banana 4", None), ("gpt-image", None), ("", None),
])
def test_model_name_normalisation(raw, expected):
    assert build_catalog.normalize_model(raw) == expected


@pytest.mark.parametrize("name, gender", [
    ("reference_women.jpg", "women"), ("woman ref.png", "women"), ("Girl reference.jpg", "women"),
    ("reference man.jpg", "men"), ("men_ref.jpg", "men"), ("ref-male.jpeg", "men"),
    ("shared reference.jpg", "shared"), ("both.jpg", "shared"),
    ("reference image.jpg", "unclear"), ("referance image.jpg", "unclear"), ("woman and man.jpg", "unclear"),
    ("romance.jpg", "unclear"),   # "man" inside a word doesn't count
])
def test_reference_gender_from_the_file_name(name, gender):
    assert build_catalog.reference_gender(name) == gender


def test_folder_to_id_mapping_covers_every_app_look_once():
    mapping = json.loads((REPO / "scripts" / "catalog" / "look_ids.json").read_text())
    app_ids = {l["id"] for l in json.loads((REPO / "Lumo" / "Resources" / "Catalog" / "catalog.json").read_text())["looks"]}
    ids = list(mapping.values())
    assert len(ids) == len(set(ids)), "no duplicate ids"
    assert set(ids) == app_ids, "every folder maps to an app look and every app look has a folder"
    assert all(k.split("/")[0] in ("filters", "templates") for k in mapping)


def test_decided_references_are_shared():
    decided = build_catalog.overrides()
    assert decided == {"filters/DAY FLASH/referance image.jpg": "shared",
                       "filters/SOFT SUNLIGHT/reference image.jpg": "shared"}


def _fixture_folder(root: pathlib.Path) -> pathlib.Path:
    src = root / "prompts"
    for kind, name, refs in (("filters", "PLAIN LOOK", []), ("templates", "ref look", ["reference man.jpg", "ref women.jpg"])):
        d = src / kind / name
        d.mkdir(parents=True)
        (d / "prompt.txt").write_text(f"women prompt for {name}")
        (d / "prompt_man.txt").write_text(f"men prompt for {name}")
        (d / "model.txt").write_text("Nano Banana 3" if refs else "nano banana 2.1")
        for preview in build_catalog.PREVIEWS:
            (d / preview).write_bytes(small_jpeg())
        for ref in refs:   # a large reference with EXIF: must come out ≤ 2048 px and metadata-free
            exif = Image.Exif()
            exif[0x010F] = "Cam"
            buf = io.BytesIO()
            Image.new("RGB", (3000, 4000), (5, 6, 7) if "man" in ref else (9, 9, 9)).save(buf, "JPEG", exif=exif.tobytes())
            (d / ref).write_bytes(buf.getvalue())
    return src


def test_build_writes_catalog_index_and_clean_references(tmp_path):
    src = _fixture_folder(tmp_path)
    out = tmp_path / "out"
    summary = build_catalog.build(source=src, out=out, now="2026-12-16T10:00:00Z")
    assert summary["looks"] == 2 and summary["reference_files"] == 2
    assert summary["version"].startswith("20261216-100000-")
    cat = json.loads((out / "catalog.json").read_text())
    assert cat["schema_version"] == 1 and cat["generated_at"] == "2026-12-16T10:00:00Z"
    ref_look = next(l for l in cat["looks"] if l["id"] == "ref-look")
    assert ref_look["model_id"] == "gemini-nano-banana-3" and ref_look["cost"] == 1
    assert "output_size" not in ref_look and "output" not in ref_look, "no override: the stack default applies"
    assert len(ref_look["references"]["women"]) == 1 and len(ref_look["references"]["men"]) == 1
    assert ref_look["references"]["women"] != ref_look["references"]["men"]
    for key in ref_look["references"]["women"] + ref_look["references"]["men"]:
        data = (out / "references" / pathlib.Path(key).name).read_bytes()
        assert key == f"catalog/references/{hashlib.sha256(data).hexdigest()}.jpg", "named by content hash"
        with Image.open(io.BytesIO(data)) as img:
            assert max(img.size) == 2048 and img.format == "JPEG" and not img.getexif()
    index = json.loads((out / "index.json").read_text())
    assert index["version"] == cat["version"]
    for entry in index["looks"]:
        assert set(entry) == {"id", "kind", "genders", "cost"}, "no prompts, models or references in the index"
    assert "prompt" not in (out / "index.json").read_text()


def test_build_refuses_unknown_models(tmp_path):
    src = _fixture_folder(tmp_path)
    (src / "filters" / "PLAIN LOOK" / "model.txt").write_text("some other model")
    with pytest.raises(SystemExit):
        build_catalog.build(source=src, out=tmp_path / "out")


# ── Catalog cache ────────────────────────────────────────────────────────────────────────────────────────────

def test_catalog_cache_refreshes_after_five_minutes(env, monkeypatch):
    s, _ = env
    now = [1000.0]
    monkeypatch.setattr(catalog.cache, "clock", lambda: now[0])
    catalog.cache.clear()
    assert catalog.info("test-look").cost == 1
    changed = [dict(l, cost=5) if l["id"] == "test-look" else l for l in catalog_looks()]
    seed_catalog(s, changed, version="test-2")
    now[0] += 299
    assert catalog.info("test-look").cost == 1, "cached for 5 minutes"
    now[0] += 2
    assert catalog.info("test-look").cost == 5, "reloaded after 5 minutes"


def test_look_repr_never_shows_prompts(env):
    look = catalog.get("test-look")
    assert "prompt" not in repr(look)


# ── Request building ─────────────────────────────────────────────────────────────────────────────────────────

@pytest.mark.parametrize("w, h, ratio", [
    (1000, 1000, "1:1"), (1200, 1600, "3:4"), (1600, 1200, "4:3"), (1080, 1920, "9:16"), (1920, 1080, "16:9"),
    (1600, 2000, "4:5"), (2100, 900, "21:9"), (800, 1200, "2:3"), (0, 10, "1:1"),
])
def test_closest_supported_aspect_ratio(w, h, ratio):
    assert provider_request.closest_ratio(w, h) == ratio


def test_request_order_photo_then_references_then_prompt(env):
    look = catalog.get("ref-look")
    photo, ref = small_jpeg(300, 400), small_jpeg(10, 10)
    req = provider_request.build(look, "men", photo, 300, 400, [ref])
    assert [p.role for p in req.images] == ["photo", "reference"]
    assert req.images[0].data == photo and req.images[1].data == ref
    assert req.prompt == look.prompt("men") and req.model_id == "gemini-nano-banana-3"
    assert req.aspect_ratio == "3:4" and req.image_size == "2K"
    body = gemini.body(req)
    parts = body["contents"][0]["parts"]
    assert [("inlineData" in p, "text" in p) for p in parts] == [(True, False), (True, False), (False, True)]
    assert body["generationConfig"]["imageConfig"] == {"aspectRatio": "3:4", "imageSize": "2K"}
    shape = req.shape()
    assert "test prompt" not in json.dumps(shape) and shape["prompt_length"] == len(look.prompt("men"))


def test_worker_records_the_request_shape_and_zero_usage(env):
    s, q = env
    u = make_user()
    plain, _ = jobs.create(u, "test-look", upload(s, u), "a", gender="women")
    worker.process(q.messages[-1])
    ref, _ = jobs.create(u, "ref-look", upload(s, u), "b", gender="men")
    worker.process(q.messages[-1])
    with db.conn().cursor() as cur:
        cur.execute("select id, request_shape, input_tokens, output_tokens, thinking_tokens, est_cost_usd "
                    "from app.jobs where user_id = %s", (u.id,))
        rows = {str(r["id"]): r for r in cur.fetchall()}
    a, b = rows[str(plain["id"])], rows[str(ref["id"])]
    assert a["request_shape"]["image_count"] == 1 and a["request_shape"]["model_id"] == "gemini-nano-banana-2.1"
    assert b["request_shape"]["image_count"] == 2 and b["request_shape"]["model_id"] == "gemini-nano-banana-3"
    assert [i["role"] for i in b["request_shape"]["images"]] == ["photo", "reference"]
    assert b["request_shape"]["images"][1]["bytes"] == len(s.get(REF_KEY))
    men_prompt = catalog.get("ref-look").prompt("men")
    assert b["request_shape"]["prompt_hash"] == hashlib.sha256(men_prompt.encode()).hexdigest()[:8], "men's prompt"
    assert (a["input_tokens"], a["output_tokens"], a["thinking_tokens"], float(a["est_cost_usd"])) == (0, 0, 0, 0.0)


def test_gemini_usage_and_estimated_cost(monkeypatch):
    monkeypatch.setitem(gemini.PRICES_PER_MILLION, "gemini-nano-banana-3", (2.0, 10.0, 30.0))
    payload = {"usageMetadata": {"promptTokenCount": 1000, "candidatesTokenCount": 1300, "thoughtsTokenCount": 200}}
    u = gemini.usage(payload, "gemini-nano-banana-3")
    assert (u.input_tokens, u.output_tokens, u.thinking_tokens) == (1000, 1300, 200)
    assert u.est_cost_usd == pytest.approx((1000 * 2.0 + 200 * 10.0 + 1300 * 30.0) / 1_000_000)
    assert gemini.usage({}, "unknown").est_cost_usd == 0


# ── Job checks and endpoints ─────────────────────────────────────────────────────────────────────────────────

def test_unknown_look_is_404(env):
    s, _ = env
    u = make_user()
    with pytest.raises(APIError) as e:
        jobs.create(u, "no-such-look", upload(s, u), "k")
    assert (e.value.status, e.value.code) == (404, "unknown_look")


def test_gender_the_look_does_not_support_is_400(env):
    s, q = env
    u = make_user()
    with pytest.raises(APIError) as e:
        jobs.create(u, "women-only", upload(s, u), "k", gender="men")
    assert (e.value.status, e.value.code) == (400, "gender_unavailable")
    jobs.create(u, "women-only", upload(s, u), "k2", gender="women")
    assert len(q.messages) == 1


@pytest.fixture()
def client(env, monkeypatch):
    users = {}
    monkeypatch.setattr(auth, "verify", lambda token, **_: users[token])
    c = TestClient(api.app)
    c.users = users
    return c


def test_looks_endpoint_is_public_and_has_no_prompts_or_models(client):
    r = client.get("/v1/looks")
    assert r.status_code == 200
    looks = {l["id"]: l for l in r.json()["looks"]}
    assert looks["women-only"]["genders"] == ["women"] and looks["pricey"]["cost"] == 3
    assert all(set(l) == {"id", "kind", "genders", "cost"} for l in looks.values())
    assert "prompt" not in r.text and "nano-banana" not in r.text and "catalog/references" not in r.text


def test_request_shape_endpoint_is_test_mode_and_owner_only(client, env, monkeypatch):
    s, q = env
    a, b = make_user(), make_user()
    client.users.update({a.id: a, b.id: b})
    job, _ = jobs.create(a, "ref-look", upload(s, a), "k")
    worker.process(q.messages[-1])
    path = f"/v1/dev/jobs/{job['id']}/request-shape"
    r = client.get(path, headers={"Authorization": f"Bearer {a.id}"})
    assert r.status_code == 200 and r.json()["request_shape"]["image_count"] == 2
    assert r.json()["usage"] == {"input_tokens": 0, "output_tokens": 0, "thinking_tokens": 0, "est_cost_usd": 0.0}
    assert "test prompt" not in r.text
    assert client.get(path, headers={"Authorization": f"Bearer {b.id}"}).status_code == 404
    from lumo import config
    monkeypatch.setattr(config, "TEST_MODE", False)
    assert client.get(path, headers={"Authorization": f"Bearer {a.id}"}).status_code == 404
