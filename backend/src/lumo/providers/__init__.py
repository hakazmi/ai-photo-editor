"""Provider selection. HARD GUARD: Gemini only when IMAGE_PROVIDER_MODE == "gemini"; in fake mode the Gemini path is
never reached, whatever the job or look says.

Fallback slot: a fal.ai provider (`FalProvider`) would go here, used when Gemini fails with Retryable on the last
attempt. Not built in the testing phase."""
from __future__ import annotations

from .. import config
from .base import ImageProvider
from .fake import FakeProvider


def get_provider(mode: str | None = None) -> ImageProvider:
    mode = mode or config.IMAGE_PROVIDER_MODE
    if mode == "gemini" and config.IMAGE_PROVIDER_MODE == "gemini":
        from .gemini import GeminiProvider

        return GeminiProvider()
    return FakeProvider()
