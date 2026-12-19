"""Runtime configuration. Plain settings come from env vars (set by the SAM template); secrets come from SSM
(`/lumo/<stage>/<name>`, decrypted, cached per container). Never log secret values."""
from __future__ import annotations

import functools
import os

STAGE = os.environ.get("STAGE", "dev")
if STAGE != "dev":
    # Testing phase: staging only. /lumo/prod/* must never be read by this code.
    raise RuntimeError("Only the dev (staging) stage is allowed in the testing phase")

SSM_PREFIX = f"/lumo/{STAGE}"
IMAGE_PROVIDER_MODE = os.environ.get("IMAGE_PROVIDER_MODE", "fake")   # fake | gemini
TEST_MODE = os.environ.get("TEST_MODE", "false").lower() == "true"
STARTER_TEST_CREDITS = int(os.environ.get("STARTER_TEST_CREDITS", "100"))
MAX_ACTIVE_JOBS_PER_USER = int(os.environ.get("MAX_ACTIVE_JOBS_PER_USER", "0"))   # 0 = unlimited
# Real (gemini) jobs per UTC day across all users; then new jobs get 503 daily_capacity_reached (nothing spent).
GLOBAL_DAILY_JOB_CAP = int(os.environ.get("GLOBAL_DAILY_JOB_CAP", "150"))
BUCKET = os.environ.get("BUCKET", "")
QUEUE_URL = os.environ.get("QUEUE_URL", "")
SUPABASE_URL = os.environ.get("SUPABASE_URL", "").rstrip("/")   # public project URL (JWKS + issuer)
REGION = os.environ.get("AWS_REGION", "us-east-1")
MAX_RECEIVE_COUNT = int(os.environ.get("MAX_RECEIVE_COUNT", "3"))
# Sign in with Apple (not secrets; the .p8 key is SSM `apple_siwa_private_key`).
APPLE_TEAM_ID = os.environ.get("APPLE_TEAM_ID", "")
APPLE_KEY_ID = os.environ.get("APPLE_KEY_ID", "")
APPLE_CLIENT_ID = os.environ.get("APPLE_CLIENT_ID", "com.syarix.lumo")
# Cloud library (signed-in users' library/ + creations): off. The code, tables and tests stay.
CLOUD_LIBRARY_ENABLED = os.environ.get("CLOUD_LIBRARY_ENABLED", "false").lower() == "true"
# Daily cleanup (cleanup.py). Dry run logs counts and deletes nothing.
JOB_RETENTION_DAYS = int(os.environ.get("JOB_RETENTION_DAYS", "90"))
GUEST_INACTIVE_DAYS = int(os.environ.get("GUEST_INACTIVE_DAYS", "90"))
USER_INACTIVE_DAYS = int(os.environ.get("USER_INACTIVE_DAYS", "365"))
CLEANUP_DRY_RUN = os.environ.get("CLEANUP_DRY_RUN", "true").lower() == "true"
# RevenueCat webhook: store environments whose events change credits/plans (comma-separated; staging: SANDBOX).
REVENUECAT_ENVIRONMENTS = {e.strip().upper() for e in os.environ.get("REVENUECAT_ENVIRONMENT", "SANDBOX").split(",")
                           if e.strip()}

MAX_UPLOAD_BYTES = 8 * 1024 * 1024
UPLOAD_URL_SECONDS = 300
RESULT_URL_SECONDS = 3600
# Gemini imageConfig.imageSize for every look (a catalog look may override it with `output_size`).
OUTPUT_IMAGE_SIZE = os.environ.get("OUTPUT_IMAGE_SIZE", "2K")
IMAGE_SIZES = ("512", "1K", "2K", "4K")
RESULT_RETENTION_DAYS = 3      # results/ lifecycle; matches the app's "kept for 3 days" text
LAST_SEEN_INTERVAL_SECONDS = 3600   # profiles.last_seen_at is written at most once an hour per user
MAX_IMPORTS_PER_DAY = 200
STUCK_AFTER_MINUTES = 15


def dev_user_ids() -> set[str]:
    """SSM `dev_user_ids` (comma-separated): the only users the /v1/dev/* endpoints answer. Missing = nobody."""
    try:
        raw = secret("dev_user_ids")
    except Exception:   # noqa: BLE001 - not configured: no dev access
        return set()
    return {part.strip() for part in raw.split(",") if part.strip()}


@functools.cache
def secret(name: str) -> str:
    """SSM SecureString `/lumo/<stage>/<name>`, decrypted once per container."""
    import boto3

    ssm = boto3.client("ssm", region_name=REGION)
    return ssm.get_parameter(Name=f"{SSM_PREFIX}/{name}", WithDecryption=True)["Parameter"]["Value"]
