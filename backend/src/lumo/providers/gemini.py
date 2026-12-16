"""Gemini image provider. WRITTEN BUT NOT USED in the testing phase: the worker only builds it when
IMAGE_PROVIDER_MODE=gemini, and the constructor refuses otherwise. Key: SSM `gemini_api_key` (x-goog-api-key header).
Builds the request from the worker's ProviderRequest (the S3 catalog's model id, prompt and references). Never log
prompts, keys or image data."""
from __future__ import annotations

import base64
import json
import socket
import urllib.error
import urllib.request

from .. import config
from .base import Blocked, ImageProvider, ProviderFailed, ProviderResult, Retryable, Usage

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

    def generate(self, request, test_outcome=None) -> ProviderResult:
        req = urllib.request.Request(ENDPOINT.format(model=api_model(request.model_id)),
                                     data=json.dumps(body(request)).encode(),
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
        result = parse(payload)
        result.usage = usage(payload, request.model_id)
        return result


# Our catalog model ids → the API's model names. Fill in before the "green signal for Gemini" (an unmapped id is sent
# as is). Kept here, in the backend only; never in the app or logs.
API_MODELS: dict[str, str] = {}

# USD per 1M tokens (input, output incl. thinking) per catalog model id: placeholders until the price list is
# confirmed; the estimate is 0 for an unknown model.
PRICES_PER_MILLION: dict[str, tuple[float, float]] = {}


def api_model(model_id: str) -> str:
    return API_MODELS.get(model_id, model_id)


def body(request) -> dict:
    """generateContent body from a ProviderRequest: images in the request's order (photo, then references), then the
    prompt; IMAGE output at the requested aspect ratio and size."""
    parts = [{"inline_data": {"mime_type": p.mime_type, "data": base64.b64encode(p.data).decode()}}
             for p in request.images]
    parts.append({"text": request.prompt})
    return {"contents": [{"role": "user", "parts": parts}],
            "generationConfig": {"responseModalities": ["IMAGE"],
                                 "imageConfig": {"aspectRatio": request.aspect_ratio,
                                                 "imageSize": request.image_size}}}


def usage(payload: dict, model_id: str) -> Usage:
    """Token counts from `usageMetadata` and the estimated cost."""
    meta = payload.get("usageMetadata") or {}
    prompt_tokens = int(meta.get("promptTokenCount") or 0)
    output_tokens = int(meta.get("candidatesTokenCount") or 0)
    thinking_tokens = int(meta.get("thoughtsTokenCount") or 0)
    price_in, price_out = PRICES_PER_MILLION.get(model_id, (0.0, 0.0))
    cost = (prompt_tokens * price_in + (output_tokens + thinking_tokens) * price_out) / 1_000_000
    return Usage(prompt_tokens, output_tokens, thinking_tokens, round(cost, 6))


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
