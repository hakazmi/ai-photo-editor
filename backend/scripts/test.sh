#!/bin/bash
# Unit tests (local Docker Postgres, fakes; no AWS/Supabase/Gemini) and, with --staging, the staging DB integration tests.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -x .venv/bin/python ]] || { python3.12 -m venv .venv && .venv/bin/pip install -q -r requirements-dev.txt; }
.venv/bin/python -m pytest
if [[ "${1:-}" == "--staging" ]]; then
  AWS_PROFILE=lumo AWS_REGION=us-east-1 .venv/bin/python -m pytest tests/integration -m staging
fi
