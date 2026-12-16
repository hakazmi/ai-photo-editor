#!/usr/bin/env python3
"""STAGING only: give a user purchased credits (with a credit_ledger row), for testers on the allowlist.
Prints the masked email and the balance before/after only (no user ids, tokens or DB URL).
Usage: AWS_PROFILE=lumo AWS_REGION=us-east-1 PYTHONPATH=src .venv/bin/python scripts/dev_credits.py <user_id> --add 100"""
import argparse
import os
import sys
import uuid

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src"))
os.environ.setdefault("STAGE", "dev")
from lumo import credits, db  # noqa: E402


def mask(email: str | None) -> str:
    if not email or "@" not in email:
        return "(no email)"
    local, domain = email.split("@", 1)
    return f"{local[:2]}***@{domain[:2]}***.{domain.rsplit('.', 1)[-1]}"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("user_id")
    parser.add_argument("--add", type=int, required=True, help="purchased credits to add (1–1000)")
    args = parser.parse_args()
    if not 1 <= args.add <= 1000:
        sys.exit("dev_credits: --add must be 1–1000")
    uuid.UUID(args.user_id)
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("select email from auth.users where id = %s", (args.user_id,))
        row = cur.fetchone()
        if not row:
            sys.exit("dev_credits: no such user in staging")
        before = credits.lock_profile(cur, args.user_id)["purchased_credits"]
        cur.execute("update app.profiles set purchased_credits = purchased_credits + %s, updated_at = now() "
                    "where user_id = %s", (args.add, args.user_id))
        credits.ledger(cur, args.user_id, 0, args.add, "dev_grant", f"dev:{uuid.uuid4()}")
    print(f"dev_credits: {mask(row['email'])} purchased {before} → {before + args.add}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
