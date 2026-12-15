"""Gemini image provider. WRITTEN BUT NOT USED in the testing phase: the worker only builds it when
IMAGE_PROVIDER_MODE=gemini, and the constructor refuses otherwise. Key: SSM `gemini_api_key` (x-goog-api-key header).
Prompt + model from looks.json. Never log prompts, keys or image data."""
from __future__ import annotations

import base64
import json
import os
import socket
import urllib.error
import urllib.request

from .. import config, looks
from .base import Blocked, ImageProvider, ProviderFailed, ProviderResult, Retryable

ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent"
TIMEOUT_SECONDS = 90


class GeminiDisabled(RuntimeError):
    pass


class GeminiProvider(ImageProvider):
    name = "gemini"

    def __init__(self):
        if config.IMAGE_PROVIDER_MODE != "gemini":
            raise GeminiDisabled("Gemini is off (IMAGE_PROVIDER_MODE is not gemini)")
        self._key = config.secret("gemini_api_key")

    def generate(self, image, width, height, look, gender, test_outcome=None) -> ProviderResult:
        parts = [{"text": look.prompt(gender)},
                 {"inline_data": {"mime_type": "image/jpeg", "data": base64.b64encode(image).decode()}}]
        for ref in look.references:
            path = os.path.join(looks.LOOKDATA_DIR, ref)
            if os.path.exists(path):
                with open(path, "rb") as f:
                    parts.append({"inline_data": {"mime_type": "image/jpeg", "data": base64.b64encode(f.read()).decode()}})
        body = {"contents": [{"role": "user", "parts": parts}],
                "generationConfig": {"responseModalities": ["IMAGE"]}}
        req = urllib.request.Request(ENDPOINT.format(model=look.model), data=json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json", "x-goog-api-key": self._key})
        try:
            with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
                payload = json.load(resp)
        except urllib.error.HTTPError as e:
            if e.code == 429 or e.code >= 500:
                raise Retryable(f"gemini http {e.code}") from None
            raise ProviderFailed(f"gemini http {e.code}") from None
        except (socket.timeout, TimeoutError, urllib.error.URLError) as e:
            raise Retryable(f"gemini {type(e).__name__}") from None
        return parse(payload)


def parse(payload: dict) -> ProviderResult:
    """Image from a generateContent response; Blocked on a safety block or when no image came back."""
    if (payload.get("promptFeedback") or {}).get("blockReason"):
        raise Blocked("prompt blocked")
    for cand in payload.get("candidates") or []:
        for part in (cand.get("content") or {}).get("parts") or []:
            data = part.get("inline_data") or part.get("inlineData")
            if data and data.get("data"):
                mime = data.get("mime_type") or data.get("mimeType") or "image/png"
                return ProviderResult(base64.b64decode(data["data"]), mime, "png" if "png" in mime else "jpg")
    raise Blocked("no image returned")
