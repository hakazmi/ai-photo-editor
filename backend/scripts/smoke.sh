#!/bin/bash
# Deployed smoke test (staging).
#   backend/scripts/smoke.sh             full run: fake-provider stack only (creates jobs; dev endpoints need the
#                                        smoke users on the allowlist, so run it before the allowlist is deployed)
#   backend/scripts/smoke.sh --no-jobs   gemini-mode stack: only steps that create no job (0 generations)
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -x .venv/bin/python ]] || { python3.12 -m venv .venv && .venv/bin/pip install -q -r requirements-dev.txt; }
AWS_PROFILE=lumo AWS_REGION=us-east-1 PYTHONPATH=src .venv/bin/python scripts/smoke.py "$@"
