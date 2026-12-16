"""Lambda entry points."""
from __future__ import annotations

import logging

from mangum import Mangum

logging.getLogger().setLevel(logging.INFO)

from . import cleanup as _cleanup, sweeper as _sweeper, worker as _worker  # noqa: E402
from .api import app  # noqa: E402

api = Mangum(app, lifespan="off")


def worker(event, context):
    return _worker.handler(event, context)


def sweeper(event, context):
    return _sweeper.handler(event, context)


def cleanup(event, context):
    return _cleanup.handler(event, context)
