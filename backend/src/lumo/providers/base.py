"""Image provider interface."""
from __future__ import annotations

from dataclasses import dataclass, field


@dataclass
class Usage:
    """Token counts from the provider (FakeProvider: zeros) and the estimated cost in USD."""
    input_tokens: int = 0
    output_tokens: int = 0
    thinking_tokens: int = 0
    est_cost_usd: float = 0.0


@dataclass
class ProviderResult:
    data: bytes
    content_type: str   # image/jpeg or image/png
    ext: str            # jpg or png
    usage: Usage = field(default_factory=Usage)


class Blocked(Exception):
    """Safety block / no image returned: fail with `blocked`, no retry."""


class ProviderFailed(Exception):
    """Permanent failure: fail now, no retry."""


class Retryable(Exception):
    """429 / 5xx / timeout: let SQS retry (the last attempt fails the job)."""


class ImageProvider:
    name = "base"

    def generate(self, request, test_outcome: str | None = None) -> ProviderResult:
        """`request`: a `providers.request.ProviderRequest` (model, images in order, prompt, output settings)."""
        raise NotImplementedError
