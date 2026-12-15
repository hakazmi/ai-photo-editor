"""Image provider interface."""
from __future__ import annotations

from dataclasses import dataclass


@dataclass
class ProviderResult:
    data: bytes
    content_type: str   # image/jpeg or image/png
    ext: str            # jpg or png


class Blocked(Exception):
    """Safety block / no image returned: fail with `blocked`, no retry."""


class ProviderFailed(Exception):
    """Permanent failure: fail now, no retry."""


class Retryable(Exception):
    """429 / 5xx / timeout: let SQS retry (the last attempt fails the job)."""


class ImageProvider:
    name = "base"

    def generate(self, image: bytes, width: int, height: int, look, gender: str, test_outcome: str | None = None
                 ) -> ProviderResult:
        raise NotImplementedError
