"""Every 10 minutes: jobs stuck in queued/processing for more than 15 minutes become failed (`timeout`), refunded."""
from __future__ import annotations

import json
import logging

from . import config, db
from .jobs import fail_and_refund

log = logging.getLogger("lumo.sweeper")
log.setLevel(logging.INFO)


def sweep() -> int:
    with db.conn().cursor() as cur:
        cur.execute("select id from app.jobs where status in ('queued', 'processing') "
                    "and updated_at < now() - make_interval(mins => %s) limit 500", (config.STUCK_AFTER_MINUTES,))
        ids = [str(r["id"]) for r in cur.fetchall()]
    failed = sum(1 for job_id in ids if fail_and_refund(job_id, "timeout"))
    log.info(json.dumps({"event": "sweep", "stuck": len(ids), "failed": failed}))
    return failed


def handler(event, context=None):
    return {"failed": sweep()}
