"""SQS jobs queue. Tests swap in a fake."""
from __future__ import annotations

import json

from . import config

_queue = None


class SQSQueue:
    def __init__(self, url: str):
        import boto3

        self.url = url
        self.sqs = boto3.client("sqs", region_name=config.REGION)

    def send(self, body: dict) -> None:
        self.sqs.send_message(QueueUrl=self.url, MessageBody=json.dumps(body))


def queue():
    global _queue
    if _queue is None:
        _queue = SQSQueue(config.QUEUE_URL)
    return _queue


def use(fake) -> None:
    """Tests only."""
    global _queue
    _queue = fake
