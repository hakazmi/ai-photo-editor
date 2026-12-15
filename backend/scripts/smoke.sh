#!/bin/bash
# Deployed smoke test (staging, fake provider). backend/scripts/smoke.sh
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -x .venv/bin/python ]] || { python3.12 -m venv .venv && .venv/bin/pip install -q -r requirements-dev.txt; }
AWS_PROFILE=lumo AWS_REGION=us-east-1 PYTHONPATH=src .venv/bin/python scripts/smoke.py
