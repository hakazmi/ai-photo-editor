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
        result.usage = usage(payload, request.model_id, request.image_size)
        return result


# Our catalog model ids → the API's model names (confirmed with the list-models endpoint on 2026-12-16: both are listed
# under exactly these names). Backend only; never in the app or logs.
API_MODELS: dict[str, str] = {
    "gemini-nano-banana-2.1": "gemini-nano-banana-2.1",
    "gemini-nano-banana-3": "gemini-nano-banana-3",
}

# USD per 1M tokens, per catalog model id: input, text/thinking output, image output.
PRICES_PER_MILLION: dict[str, tuple[float, float, float]] = {
    "gemini-nano-banana-2.1": (1.50, 7.50, 30.00),
    "gemini-nano-banana-3": (1.50, 7.50, 30.00),
}

# finishReason values that mean "no usable image for a policy/safety reason, or none at all": fail as `blocked`
# (refund, no retry). From the generateContent reference (Candidate.finishReason).
BLOCKED_FINISH = {"SAFETY", "IMAGE_SAFETY", "PROHIBITED_CONTENT", "IMAGE_PROHIBITED_CONTENT", "BLOCKLIST", "SPII",
                  "RECITATION", "IMAGE_RECITATION", "NO_IMAGE", "IMAGE_OTHER"}


# Image output tokens per generated image, by imageSize: used when usageMetadata has no per-modality breakdown.
IMAGE_OUTPUT_TOKENS: dict[str, int] = {"2K": 1680}


def api_model(model_id: str) -> str:
    return API_MODELS.get(model_id, model_id)


def body(request) -> dict:
    """generateContent body (REST camelCase) from a ProviderRequest: the images in the request's order (user photo,
    then references) as `inlineData`, then the prompt as `text`; IMAGE output with `imageConfig` aspect ratio and
    size ("1K", uppercase K)."""
    parts = [{"inlineData": {"mimeType": p.mime_type, "data": base64.b64encode(p.data).decode()}} for p in request.images]
    parts.append({"text": request.prompt})
    return {"contents": [{"role": "user", "parts": parts}],
            "generationConfig": {"responseModalities": ["IMAGE"],
                                 "imageConfig": {"aspectRatio": request.aspect_ratio,
                                                 "imageSize": request.image_size}}}


def usage(payload: dict, model_id: str, image_size: str | None = None) -> Usage:
    """Token counts from `usageMetadata` and the estimated cost: prompt tokens at the input price, thinking and text
    output at the text price, image output at the image price (`candidatesTokensDetails` by modality). Without a
    breakdown, the image tokens are the known count for `image_size` (2K: 1,680) or else all candidate tokens."""
    meta = payload.get("usageMetadata") or {}
    prompt_tokens = int(meta.get("promptTokenCount") or 0)
    output_tokens = int(meta.get("candidatesTokenCount") or 0)
    thinking_tokens = int(meta.get("thoughtsTokenCount") or 0)
    details = meta.get("candidatesTokensDetails") or []
    if details:
        image_tokens = sum(int(d.get("tokenCount") or 0) for d in details if d.get("modality") == "IMAGE")
        text_tokens = sum(int(d.get("tokenCount") or 0) for d in details if d.get("modality") != "IMAGE")
    elif image_size in IMAGE_OUTPUT_TOKENS and output_tokens >= IMAGE_OUTPUT_TOKENS[image_size]:
        image_tokens = IMAGE_OUTPUT_TOKENS[image_size]
        text_tokens = output_tokens - image_tokens
    else:
        image_tokens, text_tokens = output_tokens, 0
    price_in, price_text, price_image = PRICES_PER_MILLION.get(model_id, (0.0, 0.0, 0.0))
    cost = (prompt_tokens * price_in + (text_tokens + thinking_tokens) * price_text + image_tokens * price_image) / 1e6
    return Usage(prompt_tokens, output_tokens, thinking_tokens, round(cost, 6))


def parse(payload: dict) -> ProviderResult:
    """The generated image from a generateContent response. `Blocked` (refund, no retry) when the prompt was blocked
    (`promptFeedback.blockReason`), a candidate finished for a safety/policy reason, or no image came back.
    Interim "thought" parts are skipped; the last real image part wins."""
    if (payload.get("promptFeedback") or {}).get("blockReason"):
        raise Blocked("prompt blocked")
    image = None
    reasons = []
    for cand in payload.get("candidates") or []:
        reasons.append(cand.get("finishReason") or "")
        for part in (cand.get("content") or {}).get("parts") or []:
            if part.get("thought"):
                continue
            data = part.get("inlineData") or part.get("inline_data")
            if data and data.get("data"):
                mime = data.get("mimeType") or data.get("mime_type") or "image/png"
                image = ProviderResult(base64.b64decode(data["data"]), mime, "png" if "png" in mime else "jpg")
    if image is not None:
        return image
    if any(r in BLOCKED_FINISH for r in reasons):
        raise Blocked("safety block")
    raise Blocked("no image returned")
