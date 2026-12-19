#!/bin/bash
# Builds and deploys the STAGING stack (lumo-staging).
#   backend/scripts/deploy.sh            fake provider (default; also the rollback from gemini)
#   backend/scripts/deploy.sh --gemini   real Gemini on STAGING (green signal 2026-12-16, staging only) with the spend
#                                        caps: StarterTestCredits=0 (new guests), MaxActiveJobsPerUser=3,
#                                        GlobalDailyJobCap=150. Prod needs Haider's separate go.
# Packs src/lumo into .build/app (git-ignored; no look data: the catalog lives in S3 catalog/, see
# scripts/catalog/sync_catalog.sh), builds Linux arm64 wheels (sam build --use-container when Docker runs, else pip
# --platform manylinux2014_aarch64), deploys with profile lumo / us-east-1. Never prints secrets.
set -euo pipefail
cd "$(dirname "$0")/.."
BACKEND="$PWD"; ROOT="$(cd .. && pwd)"
PROFILE=lumo; REGION=us-east-1; STACK=lumo-staging
case "${1:-}" in
  "")       MODE=fake;   CAPS="StarterTestCredits=100 MaxActiveJobsPerUser=0 GlobalDailyJobCap=150" ;;
  --gemini) MODE=gemini; CAPS="StarterTestCredits=0 MaxActiveJobsPerUser=3 GlobalDailyJobCap=150" ;;
  *) echo "usage: backend/scripts/deploy.sh [--gemini]"; exit 1 ;;
esac

# Public staging project URL (not a secret) from .env.staging. Never .env.prod.
SUPABASE_URL="$(grep -E '^[[:space:]]*(export[[:space:]]+)?SUPABASE_URL=' "$ROOT/.env.staging" | tail -1 | cut -d= -f2- | tr -d '"'"'"' [:space:]')"
SUPABASE_URL="${SUPABASE_URL%/}"
[[ "$SUPABASE_URL" =~ ^https://[a-z0-9]+\.supabase\.co$ ]] || { echo "deploy: SUPABASE_URL in .env.staging is missing or malformed"; exit 1; }

echo "deploy: packing .build/app"
rm -rf .build/app && mkdir -p .build/app
cp -R src/lumo .build/app/lumo
find .build/app -name '__pycache__' -prune -exec rm -rf {} +
# The look catalog (prompts, models, references) is NOT packed: the Lambdas read it from S3 catalog/
# (scripts/catalog/sync_catalog.sh). Refuse to ship if any look data slipped into the package.
if find .build/app \( -name 'looks.json' -o -name 'catalog.json' -o -name 'prompt*.txt' \) | grep -q .; then
  echo "deploy: look data found in the package; refusing"; exit 1
fi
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

echo "deploy: sam deploy $STACK (ImageProviderMode=$MODE; $CAPS)"
sam deploy --template-file .aws-sam/build/template.yaml --stack-name "$STACK" --resolve-s3 \
  --capabilities CAPABILITY_IAM --no-confirm-changeset --no-fail-on-empty-changeset \
  --profile "$PROFILE" --region "$REGION" \
  --parameter-overrides Stage=dev "ImageProviderMode=$MODE" TestMode=true $CAPS \
      CloudLibraryEnabled=false CleanupDryRun=true RevenueCatEnvironment=SANDBOX "SupabaseUrl=$SUPABASE_URL" \
  --tags project=lumo stage=dev 2>&1 | grep -E 'Successfully|Error|FAILED|No changes|ROLLBACK' || true

aws cloudformation describe-stacks --stack-name "$STACK" --profile "$PROFILE" --region "$REGION" \
  --query 'Stacks[0].[StackStatus, Outputs[?OutputKey==`FunctionUrl`].OutputValue | [0]]' --output text
