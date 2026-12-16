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

MAX_UPLOAD_BYTES = 8 * 1024 * 1024
UPLOAD_URL_SECONDS = 300
RESULT_URL_SECONDS = 3600
RESULT_RETENTION_DAYS = 3      # results/ lifecycle; matches the app's "kept for 3 days" text
LAST_SEEN_INTERVAL_SECONDS = 3600   # profiles.last_seen_at is written at most once an hour per user
MAX_IMPORTS_PER_DAY = 200
STUCK_AFTER_MINUTES = 15


@functools.cache
def secret(name: str) -> str:
    """SSM SecureString `/lumo/<stage>/<name>`, decrypted once per container."""
    import boto3

    ssm = boto3.client("ssm", region_name=REGION)
    return ssm.get_parameter(Name=f"{SSM_PREFIX}/{name}", WithDecryption=True)["Parameter"]["Value"]
