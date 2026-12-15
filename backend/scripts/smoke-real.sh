#!/bin/bash
# ONE real Gemini generation (no retries). DO NOT RUN until Haider says "green signal for Gemini".
# Prints only the HTTP status code and the first 300 characters of any error body — never the key, prompt or image.
#   LUMO_GEMINI_GREEN_SIGNAL=yes backend/scripts/smoke-real.sh [look_id] [photo.jpg]
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${LUMO_GEMINI_GREEN_SIGNAL:-}" != "yes" ]]; then
  echo "smoke-real: refused. Real Gemini calls need Haider's 'green signal for Gemini' (set LUMO_GEMINI_GREEN_SIGNAL=yes)."
  exit 1
fi
LOOK="${1:-bg-cleaner}"; PHOTO="${2:-}"
AWS_PROFILE=lumo AWS_REGION=us-east-1 STAGE=dev IMAGE_PROVIDER_MODE=gemini LOOKDATA_DIR="$PWD/../server" \
PYTHONPATH=src .venv/bin/python - "$LOOK" "$PHOTO" <<'PY'
import base64, io, json, sys, time, urllib.error, urllib.request
from PIL import Image
from lumo import config, looks
from lumo.providers.gemini import ENDPOINT

look_id, photo = sys.argv[1], sys.argv[2]
look = looks.get(look_id)
if look is None:
    sys.exit(f"smoke-real: unknown look {look_id}")
if photo:
    data = open(photo, "rb").read()
else:
    buf = io.BytesIO(); Image.new("RGB", (768, 1024), (180, 150, 130)).save(buf, "JPEG"); data = buf.getvalue()
body = {"contents": [{"role": "user", "parts": [{"text": look.prompt("women")},
        {"inline_data": {"mime_type": "image/jpeg", "data": base64.b64encode(data).decode()}}]}],
        "generationConfig": {"responseModalities": ["IMAGE"]}}
req = urllib.request.Request(ENDPOINT.format(model=look.model), data=json.dumps(body).encode(),
      headers={"Content-Type": "application/json", "x-goog-api-key": config.secret("gemini_api_key")})
start = time.monotonic()
try:
    with urllib.request.urlopen(req, timeout=120) as r:          # one call, no retries
        payload = json.load(r)
        parts = [p for c in payload.get("candidates", []) for p in c.get("content", {}).get("parts", [])]
        has_image = any((p.get("inline_data") or p.get("inlineData")) for p in parts)
        print(f"status {r.status} | image returned: {has_image} | {time.monotonic() - start:.1f}s")
except urllib.error.HTTPError as e:
    print(f"status {e.code} | error: {e.read().decode(errors='replace')[:300]}")
except Exception as e:
    print(f"status none | error: {type(e).__name__}")
PY
