"""API errors: always `{"error": {"code", "message"}}`."""
from __future__ import annotations


class APIError(Exception):
    def __init__(self, status: int, code: str, message: str):
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


def not_found(what: str = "Not found") -> APIError:
    return APIError(404, "not_found", what)


def bad_request(message: str) -> APIError:
    return APIError(400, "bad_request", message)
