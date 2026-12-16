#!/bin/bash
# Builds and deploys the STAGING stack (lumo-staging) with ImageProviderMode=fake. One command:
#   backend/scripts/deploy.sh
# Packs src/lumo + server/looks.json (+ its reference images) into .build/app (git-ignored; looks.json lives only in
# the deployed artifact), builds Linux arm64 wheels (sam build --use-container when Docker runs, else pip
# --platform manylinux2014_aarch64), deploys with profile lumo / us-east-1. Never prints secrets.
set -euo pipefail
cd "$(dirname "$0")/.."
BACKEND="$PWD"; ROOT="$(cd .. && pwd)"
PROFILE=lumo; REGION=us-east-1; STACK=lumo-staging

# Public staging project URL (not a secret) from .env.staging. Never .env.prod.
SUPABASE_URL="$(grep -E '^[[:space:]]*(export[[:space:]]+)?SUPABASE_URL=' "$ROOT/.env.staging" | tail -1 | cut -d= -f2- | tr -d '"'"'"' [:space:]')"
SUPABASE_URL="${SUPABASE_URL%/}"
[[ "$SUPABASE_URL" =~ ^https://[a-z0-9]+\.supabase\.co$ ]] || { echo "deploy: SUPABASE_URL in .env.staging is missing or malformed"; exit 1; }

echo "deploy: packing .build/app"
rm -rf .build/app && mkdir -p .build/app/lookdata
cp -R src/lumo .build/app/lumo
find .build/app -name '__pycache__' -prune -exec rm -rf {} +
cp "$ROOT/server/looks.json" .build/app/lookdata/looks.json
python3 - "$ROOT" "$BACKEND/.build/app/lookdata" <<'PY'
import json, os, shutil, sys
root, dest = sys.argv[1], sys.argv[2]
n = 0
for look in json.load(open(os.path.join(dest, "looks.json")))["looks"]:
    for ref in look.get("references", []):
        src = os.path.join(root, ref)
        if os.path.exists(src):
            os.makedirs(os.path.dirname(os.path.join(dest, ref)), exist_ok=True)
            shutil.copy2(src, os.path.join(dest, ref)); n += 1
print(f"deploy: {n} reference image(s) packed")
PY
cp requirements.txt .build/app/requirements.txt

if docker info >/dev/null 2>&1; then
  # SAM looks for /var/run/docker.sock; Docker Desktop's context may use another socket.
  export DOCKER_HOST="${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null)}"
  echo "deploy: sam build --use-container (arm64)"
  sam build --use-container --template template.yaml --cached --parallel 2>&1 | grep -E 'Error|Build Succeeded' || true
  [[ -f .aws-sam/build/template.yaml ]] || { echo "deploy: sam build failed"; exit 1; }
else
  echo "deploy: Docker not running → pip manylinux2014_aarch64 wheels"
  pip install --quiet --platform manylinux2014_aarch64 --only-binary=:all: --python-version 3.12 \
      --implementation cp --target .build/app -r requirements.txt
  rm .build/app/requirements.txt
  sam build --template template.yaml >/dev/null
fi

echo "deploy: sam deploy $STACK (ImageProviderMode=fake)"
sam deploy --template-file .aws-sam/build/template.yaml --stack-name "$STACK" --resolve-s3 \
  --capabilities CAPABILITY_IAM --no-confirm-changeset --no-fail-on-empty-changeset \
  --profile "$PROFILE" --region "$REGION" \
  --parameter-overrides Stage=dev ImageProviderMode=fake TestMode=true StarterTestCredits=100 \
      MaxActiveJobsPerUser=0 CloudLibraryEnabled=false CleanupDryRun=true "SupabaseUrl=$SUPABASE_URL" \
  --tags project=lumo stage=dev 2>&1 | grep -E 'Successfully|Error|FAILED|No changes|ROLLBACK' || true

aws cloudformation describe-stacks --stack-name "$STACK" --profile "$PROFILE" --region "$REGION" \
  --query 'Stacks[0].[StackStatus, Outputs[?OutputKey==`FunctionUrl`].OutputValue | [0]]' --output text
