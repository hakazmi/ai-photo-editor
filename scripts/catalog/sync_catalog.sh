#!/bin/bash
# Look catalog → the STAGING media bucket's catalog/ prefix: validate → build → upload. One command:
#   scripts/catalog/sync_catalog.sh
# Uploads (private bucket, SSE-S3, no lifecycle rule on catalog/): references/<sha256>.jpg first, then index.json
# (the API's ids / kinds / genders / cost) and catalog.json (worker only). The live catalog is kept as
# catalog/previous.json (+ previous-index.json) for rollback:
#   aws s3 cp s3://<bucket>/catalog/previous.json s3://<bucket>/catalog/catalog.json --sse AES256 --profile lumo --region us-east-1
#   aws s3 cp s3://<bucket>/catalog/previous-index.json s3://<bucket>/catalog/index.json --sse AES256 --profile lumo --region us-east-1
# Prints counts and the new version only: never prompt text, model names or file contents.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PROFILE=lumo; REGION=us-east-1; STACK=lumo-staging
PY="$ROOT/backend/.venv/bin/python"; [[ -x "$PY" ]] || PY=python3
OUT="$ROOT/server/catalog-build"

"$PY" "$ROOT/scripts/catalog/build_catalog.py" report > /dev/null || {
  echo "sync: validation failed: run scripts/catalog/build_catalog.py report"; exit 1; }
SUMMARY="$("$PY" "$ROOT/scripts/catalog/build_catalog.py" build)"
export SUMMARY

BUCKET="$(aws cloudformation describe-stacks --stack-name "$STACK" --profile "$PROFILE" --region "$REGION" \
  --query 'Stacks[0].Outputs[?OutputKey==`BucketName`].OutputValue' --output text)"
S3="s3://$BUCKET/catalog"
AWS=(--profile "$PROFILE" --region "$REGION" --only-show-errors)

# Keep the live catalog for rollback (server-side copy; nothing is downloaded or printed).
if aws s3api head-object --bucket "$BUCKET" --key catalog/catalog.json --profile "$PROFILE" --region "$REGION" >/dev/null 2>&1; then
  aws s3 cp "$S3/catalog.json" "$S3/previous.json" --sse AES256 "${AWS[@]}"
  aws s3 cp "$S3/index.json" "$S3/previous-index.json" --sse AES256 "${AWS[@]}"
fi
# References first (content-addressed: an old catalog's keys stay valid), then the index, then the catalog.
aws s3 sync "$OUT/references" "$S3/references" --sse AES256 --content-type image/jpeg "${AWS[@]}"
aws s3 cp "$OUT/index.json" "$S3/index.json" --sse AES256 --content-type application/json "${AWS[@]}"
aws s3 cp "$OUT/catalog.json" "$S3/catalog.json" --sse AES256 --content-type application/json "${AWS[@]}"

"$PY" - <<'PY'
import json, os
s = json.loads(os.environ["SUMMARY"])
models = ", ".join(f"{k.rsplit('-', 1)[-1]}: {v}" for k, v in s["models"].items())
print(f"sync: catalog {s['version']} uploaded: {s['looks']} looks ({models} by model version), "
      f"{s['looks_with_references']} with references, {s['reference_files']} reference file(s) "
      f"{s['reference_bytes'] // 1024} KB, catalog {s['catalog_bytes'] // 1024} KB, index {s['index_bytes'] // 1024} KB")
PY
echo "sync: the Lambdas pick it up within 5 minutes (cache)."
