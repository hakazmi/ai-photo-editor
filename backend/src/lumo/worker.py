"""SQS worker: one job per message (batch size 1). Re-encodes the input (upright, no EXIF/GPS, ≤ 2048 px), calls the
provider, saves results/<user>/<job>.<ext> (kept 3 days), marks the job done and deletes the input photo. With the
cloud library on, signed-in users also get a library/ copy + a creation row. Permanent errors fail + refund now (and
delete the input); retryable ones raise (SQS retries, the input stays) until the last attempt."""
from __future__ import annotations

import json
import logging
import time

from . import catalog, config, db, images
from .jobs import FINISHED, delete_input, fail_and_refund
from .library import insert_creation, is_guest_in_db, library_key
from .providers import get_provider
from .providers import request as provider_request
from .providers.base import Blocked, ProviderFailed
from .storage import storage

log = logging.getLogger("lumo.worker")
log.setLevel(logging.INFO)


def handler(event, context=None):
    for record in event.get("Records", []):
        body = json.loads(record["body"])
        receive_count = int(record.get("attributes", {}).get("ApproximateReceiveCount", "1"))
        process(body, receive_count)


def process(body: dict, receive_count: int = 1) -> str:
    """Returns the outcome (for logs/tests): done | failed:<code> | skipped. Raises to let SQS retry."""
    job_id = body["job_id"]
    started = time.monotonic()
    c = db.conn()
    with c.transaction(), c.cursor() as cur:
        cur.execute("select * from app.jobs where id = %s for update", (job_id,))
        job = cur.fetchone()
        if not job or job["status"] in FINISHED:
            _log(job_id, job, "-", started, "skipped")
            if job:
                delete_input(job["input_key"])
            return "skipped"
        cur.execute("update app.jobs set status = 'processing', attempts = attempts + 1, "
                    "started_at = coalesce(started_at, now()), updated_at = now() where id = %s", (job_id,))
    provider = get_provider()
    outcome = "done"
    try:
        look = catalog.get(job["look_id"])
        if look is None or job["gender"] not in look.genders:
            outcome = _fail(job_id, "look_not_found")
            return outcome
        clean, width, height = images.prepare_input(storage().get(job["input_key"]))
        references = [catalog.reference(key) for key in look.reference_keys(job["gender"])]
        request = provider_request.build(look, job["gender"], clean, width, height, references)
        with c.cursor() as cur:   # the request's shape (no prompt text, no image bytes), for TestMode checks
            cur.execute("update app.jobs set request_shape = %s where id = %s",
                        (json.dumps(request.shape()), job_id))
        result = provider.generate(request, test_outcome=body.get("test_outcome") if config.TEST_MODE else None)
        user_id = str(job["user_id"])
        result_key = f"results/{user_id}/{job_id}.{result.ext}"
        # The provider's bytes as-is (PNG or JPEG): EXIF/comments dropped without re-encoding, provenance kept.
        data = images.strip_metadata(result.data, keep_provenance=True)
        rw, rh = images.size_of(data)
        if rw is None:   # stripping broke it somehow: keep the original bytes untouched
            data = result.data
            rw, rh = images.size_of(data)
        storage().put(result_key, data, result.content_type)
        with c.transaction(), c.cursor() as cur:
            cur.execute("select status from app.jobs where id = %s for update", (job_id,))
            if cur.fetchone()["status"] in FINISHED:   # the sweeper or a delete got there first
                outcome = "skipped"
                storage().delete(result_key)
                return outcome
            if config.CLOUD_LIBRARY_ENABLED and not is_guest_in_db(cur, user_id):
                key = library_key(user_id, f"{job_id}.{result.ext}")
                storage().copy(result_key, key)
                insert_creation(cur, user_id, job["look_id"], key, rw, rh, job_id=job_id)
            u = result.usage
            cur.execute("update app.jobs set status = 'done', result_key = %s, provider = %s, finished_at = now(), "
                        "updated_at = now(), error_code = null, input_tokens = %s, output_tokens = %s, "
                        "thinking_tokens = %s, est_cost_usd = %s, result_width = %s, result_height = %s, "
                        "result_bytes = %s where id = %s",
                        (result_key, provider.name, u.input_tokens, u.output_tokens, u.thinking_tokens,
                         u.est_cost_usd, rw, rh, len(data), job_id))
        delete_input(job["input_key"])
        return outcome
    except images.BadImage:
        outcome = _fail(job_id, "bad_input")
        return outcome
    except Blocked:
        outcome = _fail(job_id, "blocked")
        return outcome
    except ProviderFailed:
        outcome = _fail(job_id, "provider_failed")
        return outcome
    except Exception as e:   # Retryable (429/5xx/timeout) and anything unexpected
        if receive_count >= config.MAX_RECEIVE_COUNT:
            outcome = _fail(job_id, "provider_unavailable")
            return outcome
        outcome = f"retry:{type(e).__name__}"
        raise
    finally:
        _log(job_id, job, provider.name, started, outcome)


def _fail(job_id: str, code: str) -> str:
    fail_and_refund(job_id, code)
    return f"failed:{code}"



def _log(job_id, job, provider, started, outcome) -> None:
    # Ids, provider, duration and outcome only: never prompts, keys or image data.
    log.info(json.dumps({"event": "job", "job_id": job_id, "look_id": job["look_id"] if job else None,
                         "provider": provider, "duration_ms": int((time.monotonic() - started) * 1000),
                         "outcome": outcome}))
