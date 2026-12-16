#!/bin/bash
# Writes a STAGING secret to AWS SSM as /lumo/dev/<name> (SecureString, profile lumo, region us-east-1).
# The value is read silently (not echoed, not in shell history, not in the process list) and never printed.
#
#   scripts/putsecret.sh <name>              type or paste the value at the prompt (single line)
#   scripts/putsecret.sh <name> --file <path>  multi-line value from a file (e.g. the Sign in with Apple .p8 key)
#
# Staging only: names are written under /lumo/dev/. Prod secrets (/lumo/prod/*) are created by the owner by hand.
set -euo pipefail
PROFILE=lumo; REGION=us-east-1; PREFIX=/lumo/dev

name="${1:-}"
[[ "$name" =~ ^[a-z0-9_]+$ ]] || { echo "usage: scripts/putsecret.sh <name> [--file <path>]   (name: lowercase, digits, _)"; exit 1; }

if [[ "${2:-}" == "--file" ]]; then
  file="${3:-}"
  [[ -f "$file" ]] || { echo "putsecret: no such file"; exit 1; }
  value="$(cat "$file")"
else
  read -r -s -p "Value for $PREFIX/$name (hidden): " value; echo
fi
[[ -n "$value" ]] || { echo "putsecret: empty value, nothing written"; exit 1; }

# The value goes in through a temporary file (mode 600) so it never appears on a command line.
tmp="$(mktemp)"; chmod 600 "$tmp"; trap 'rm -f "$tmp"' EXIT
printf '%s' "$value" > "$tmp"
unset value
aws ssm put-parameter --name "$PREFIX/$name" --type SecureString --overwrite --value "file://$tmp" \
  --profile "$PROFILE" --region "$REGION" --query 'Version' --output text \
  | sed "s|^|putsecret: wrote $PREFIX/$name, version |"
