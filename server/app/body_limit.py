from starlette.exceptions import HTTPException
from starlette.types import ASGIApp, Message, Receive, Scope, Send

SYNC_PREFIX = "/api/sync/"
SYNC_LIMIT = 16 * 1024 * 1024
DEFAULT_LIMIT = 128 * 1024
SYNC_JSON_VALUES = 300_000
DEFAULT_JSON_VALUES = 20_000

_REFUSAL = b'{"error":"invalid_request"}'


class RequestTooLarge(HTTPException):
    def __init__(self) -> None:
        super().__init__(413)


def limits_for(path: str) -> tuple[int, int]:
    if path.startswith(SYNC_PREFIX):
        return SYNC_LIMIT, SYNC_JSON_VALUES
    return DEFAULT_LIMIT, DEFAULT_JSON_VALUES


def _most_values_in(body: bytes) -> int:
    return body.count(b"[") + body.count(b"{") + body.count(b",")


class BodyLimitMiddleware:
    def __init__(self, app: ASGIApp) -> None:
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        limit, most_values = limits_for(scope["path"])
        for name, value in scope["headers"]:
            if name == b"content-length" and (not value.isdigit() or int(value) > limit):
                await _refuse(send)
                return
        received = values = 0

        async def counted() -> Message:
            nonlocal received, values
            message = await receive()
            if message["type"] == "http.request":
                body = message.get("body", b"")
                received += len(body)
                values += _most_values_in(body)
                if received > limit or values > most_values:
                    raise RequestTooLarge()
            return message

        await self.app(scope, counted, send)


async def _refuse(send: Send) -> None:
    await send(
        {
            "type": "http.response.start",
            "status": 413,
            "headers": [(b"content-type", b"application/json"), (b"content-length", str(len(_REFUSAL)).encode())],
        }
    )
    await send({"type": "http.response.body", "body": _REFUSAL})
