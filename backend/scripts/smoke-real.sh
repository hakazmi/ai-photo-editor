#!/bin/bash
# ONE real Gemini generation (no retries). DO NOT RUN until Haider says "green signal for Gemini".
# Builds the same ProviderRequest the worker builds (look catalog: model id, the gender's prompt, the gender's
# reference images; user photo first, then references, then the prompt; 2K (or the look's output_size) at the closest
# aspect ratio), from the
# local catalog build (scripts/catalog/build_catalog.py build → server/catalog-build/, git-ignored).
# Prints only the HTTP status, timing, token counts and the first 300 characters of any error body — never the key,
# prompt or image.
#   LUMO_GEMINI_GREEN_SIGNAL=yes backend/scripts/smoke-real.sh [look_id] [photo.jpg] [women|men]
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${LUMO_GEMINI_GREEN_SIGNAL:-}" != "yes" ]]; then
  echo "smoke-real: refused. Real Gemini calls need Haider's 'green signal for Gemini' (set LUMO_GEMINI_GREEN_SIGNAL=yes)."
  exit 1
fi
LOOK="${1:-bg-cleaner}"; PHOTO="${2:-}"; GENDER="${3:-women}"
CATALOG="$PWD/../server/catalog-build"
[[ -f "$CATALOG/catalog.json" ]] || { echo "smoke-real: build the catalog first (scripts/catalog/build_catalog.py build)"; exit 1; }
AWS_PROFILE=lumo AWS_REGION=us-east-1 STAGE=dev IMAGE_PROVIDER_MODE=gemini \
PYTHONPATH=src .venv/bin/python - "$LOOK" "$PHOTO" "$GENDER" "$CATALOG" <<'PY'
import io, json, pathlib, sys, time, urllib.error, urllib.request
from PIL import Image
from lumo import catalog, config, images
from lumo.providers import gemini, request as provider_request

look_id, photo, gender, root = sys.argv[1], sys.argv[2], sys.argv[3], pathlib.Path(sys.argv[4])
raw = next((l for l in json.loads((root / "catalog.json").read_text())["looks"] if l["id"] == look_id), None)
if raw is None:
    sys.exit(f"smoke-real: unknown look {look_id}")
look = catalog.Look(id=raw["id"], kind=raw["kind"], model_id=raw["model_id"], cost=raw["cost"],
                    image_size=raw.get("output_size") or "2K", prompts=raw["prompts"], references=raw["references"])
if gender not in look.genders:
    sys.exit(f"smoke-real: {look_id} has no {gender} prompt")
if photo:
    data = open(photo, "rb").read()
else:
    buf = io.BytesIO(); Image.new("RGB", (768, 1024), (180, 150, 130)).save(buf, "JPEG"); data = buf.getvalue()
clean, width, height = images.prepare_input(data)   # as the worker does
refs = [(root / "references" / pathlib.Path(key).name).read_bytes() for key in look.reference_keys(gender)]
req = provider_request.build(look, gender, clean, width, height, refs)   # the same request the worker sends
http = urllib.request.Request(gemini.ENDPOINT.format(model=gemini.api_model(req.model_id)),
                              data=json.dumps(gemini.body(req)).encode(),
                              headers={"Content-Type": "application/json",
                                       "x-goog-api-key": config.secret("gemini_api_key")})
start = time.monotonic()
try:
    with urllib.request.urlopen(http, timeout=120) as r:          # one call, no retries
        payload = json.load(r)
        parts = [p for c in payload.get("candidates", []) for p in c.get("content", {}).get("parts", [])]
        has_image = any((p.get("inline_data") or p.get("inlineData")) for p in parts)
        u = gemini.usage(payload, req.model_id)
        print(f"status {r.status} | image returned: {has_image} | {time.monotonic() - start:.1f}s | "
              f"{req.shape()['image_count']} image(s) sent | tokens in/out/thinking "
              f"{u.input_tokens}/{u.output_tokens}/{u.thinking_tokens} | est ${u.est_cost_usd}")
except urllib.error.HTTPError as e:
    print(f"status {e.code} | error: {e.read().decode(errors='replace')[:300]}")
except Exception as e:
    print(f"status none | error: {type(e).__name__}")
PY
