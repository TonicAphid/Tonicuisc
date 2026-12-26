"""纯 ASGI 中间件：网页会话 → 鉴权闸门 → 访问日志。

不再使用 Starlette 的 ``BaseHTTPMiddleware``：后者每多一层都会为每个请求创建
额外的内存流通道和后台任务，流式转发或高速发送本地无损文件时每个分块都要多拷贝
多次。改成纯 ASGI 协议后，零额外流拷贝，同时完整保留原有行为。

注册顺序决定嵌套顺序（后注册的在外层）：
``AuthGuardMiddleware`` → ``WebSessionMiddleware`` → ``AccessLogMiddleware``。
"""

from __future__ import annotations

import asyncio
import gzip
import queue
import threading
import time
from http.cookies import SimpleCookie
from typing import Any

from fastapi.responses import JSONResponse

from ..auth import API_KEY_HEADER, PUBLIC_PATHS
from ..web.sessions import SESSION_COOKIE, SESSIONS
from .deps import get_auth

_API_KEY_HEADER_BYTES = API_KEY_HEADER.lower().encode("latin-1")

#: 异步访问日志队列：避免事件循环里直接同步 ``print(..., flush=True)`` 阻塞协程
_LOG_QUEUE: queue.Queue[str] = queue.Queue(maxsize=4096)
_LOG_THREAD_STARTED = False
_LOG_THREAD_LOCK = threading.Lock()


def _ensure_log_writer() -> None:
    global _LOG_THREAD_STARTED
    if _LOG_THREAD_STARTED:
        return
    with _LOG_THREAD_LOCK:
        if _LOG_THREAD_STARTED:
            return

        def _worker() -> None:
            while True:
                line = _LOG_QUEUE.get()
                try:
                    print(line, flush=True)
                except Exception:
                    pass

        threading.Thread(target=_worker, name="access-log-writer", daemon=True).start()
        _LOG_THREAD_STARTED = True


def _emit_access_log(line: str) -> None:
    _ensure_log_writer()
    try:
        _LOG_QUEUE.put_nowait(line)
    except queue.Full:
        pass


def _get_header(scope: dict[str, Any], name_lower: bytes) -> str | None:
    for key, value in scope.get("headers") or ():
        if key.lower() == name_lower:
            try:
                return value.decode("latin-1")
            except Exception:
                return None
    return None


def _get_cookie(scope: dict[str, Any], cookie_name: str) -> str | None:
    raw = _get_header(scope, b"cookie")
    if not raw:
        return None
    jar = SimpleCookie()
    try:
        jar.load(raw)
    except Exception:
        return None
    morsel = jar.get(cookie_name)
    return morsel.value if morsel is not None else None


class WebSessionMiddleware:
    """把网页 HttpOnly Cookie 换成 ``X-API-Key``（必须在 ``AuthGuardMiddleware`` 外层）。"""

    def __init__(self, app: Any) -> None:
        self.app = app

    async def __call__(self, scope: dict[str, Any], receive: Any, send: Any) -> None:
        if scope.get("type") != "http":
            await self.app(scope, receive, send)
            return

        if not _get_header(scope, _API_KEY_HEADER_BYTES):
            session = SESSIONS.get(_get_cookie(scope, SESSION_COOKIE))
            if session is not None and session.api_key:
                headers = [
                    (key, value)
                    for key, value in (scope.get("headers") or ())
                    if key.lower() != _API_KEY_HEADER_BYTES
                ]
                headers.append((_API_KEY_HEADER_BYTES, session.api_key.encode("latin-1")))
                scope = {**scope, "headers": headers}
        await self.app(scope, receive, send)


class AuthGuardMiddleware:
    """除 PUBLIC_PATHS 外，所有 ``/api`` 请求都要带设备 key。"""

    def __init__(self, app: Any) -> None:
        self.app = app

    async def __call__(self, scope: dict[str, Any], receive: Any, send: Any) -> None:
        if scope.get("type") != "http":
            await self.app(scope, receive, send)
            return

        auth = get_auth()
        path = str(scope.get("path") or "")
        if auth.enabled and path.startswith("/api") and path not in PUBLIC_PATHS:
            api_key = _get_header(scope, _API_KEY_HEADER_BYTES)
            # 先走纯内存快路径，命中 5 秒缓存时不派发线程池
            verify_cached = getattr(auth, "verify_cached", None)
            device = verify_cached(api_key) if callable(verify_cached) else None
            if device is None:
                device = await asyncio.to_thread(auth.verify, api_key)
            if device is None:
                response = JSONResponse({"detail": "未授权：请先在 App 里配对设备"}, status_code=401)
                await response(scope, receive, send)
                return
            state = scope.setdefault("state", {})
            state["device"] = device
        await self.app(scope, receive, send)


class AccessLogMiddleware:
    """给每个 ``/api`` 请求打一行耗时日志：``[access] GET /api/search 200 5.482s``。

    直接包装 ASGI ``send`` 回调，在最后一个 ``http.response.body`` 块（``more_body=False``）
    发完或客户端提前断开时记账：既准确统计流式响应真实耗时，又零内存流拷贝开销。
    """

    def __init__(self, app: Any) -> None:
        self.app = app

    async def __call__(self, scope: dict[str, Any], receive: Any, send: Any) -> None:
        if scope.get("type") != "http":
            await self.app(scope, receive, send)
            return

        path = str(scope.get("path") or "")
        if not path.startswith("/api"):
            await self.app(scope, receive, send)
            return

        method = str(scope.get("method") or "GET")
        started = time.perf_counter()
        status_code = 500
        logged = False

        def log() -> None:
            nonlocal logged
            if logged:
                return
            logged = True
            elapsed = time.perf_counter() - started
            _emit_access_log(f"[access] {method} {path} {status_code} {elapsed:.3f}s")

        async def send_wrapper(message: dict[str, Any]) -> None:
            nonlocal status_code
            msg_type = message.get("type")
            if msg_type == "http.response.start":
                status_code = int(message.get("status", 500))
            await send(message)
            if msg_type == "http.response.body" and not message.get("more_body", False):
                log()

        try:
            await self.app(scope, receive, send_wrapper)
        finally:
            log()


class JsonGZipMiddleware:
    """仅对 JSON / 文本响应启用 GZip 压缩（绝不碰音频流与下载），弱网下省 80%~90% 流量。"""

    _SKIP_PREFIXES = ("/api/stream", "/api/cache", "/api/download")

    def __init__(self, app: Any, minimum_size: int = 1024, compresslevel: int = 5) -> None:
        self.app = app
        self.minimum_size = minimum_size
        self.compresslevel = compresslevel

    async def __call__(self, scope: dict[str, Any], receive: Any, send: Any) -> None:
        if scope.get("type") != "http":
            await self.app(scope, receive, send)
            return

        path = str(scope.get("path") or "")
        if any(path.startswith(prefix) for prefix in self._SKIP_PREFIXES):
            await self.app(scope, receive, send)
            return

        accept = (_get_header(scope, b"accept-encoding") or "").lower()
        if "gzip" not in accept:
            await self.app(scope, receive, send)
            return

        start_message: dict[str, Any] | None = None
        should_compress = False
        chunks: list[bytes] = []

        async def send_wrapper(message: dict[str, Any]) -> None:
            nonlocal start_message, should_compress
            msg_type = message.get("type")
            if msg_type == "http.response.start":
                status = int(message.get("status", 200))
                headers = list(message.get("headers") or ())
                content_type = ""
                has_encoding = False
                for key, value in headers:
                    lk = key.lower()
                    if lk == b"content-type":
                        content_type = value.decode("latin-1", "ignore").lower()
                    elif lk == b"content-encoding":
                        has_encoding = True
                compressible = (
                    status == 200
                    and not has_encoding
                    and (
                        content_type.startswith("application/json")
                        or content_type.startswith("text/")
                        or content_type.startswith("application/javascript")
                    )
                )
                if compressible:
                    should_compress = True
                    start_message = message
                    return
                await send(message)
                return

            if msg_type == "http.response.body" and should_compress:
                body = message.get("body") or b""
                if body:
                    chunks.append(body)
                if message.get("more_body", False):
                    return

                raw = b"".join(chunks)
                chunks.clear()
                assert start_message is not None
                headers = list(start_message.get("headers") or ())
                if len(raw) >= self.minimum_size:
                    compressed = gzip.compress(raw, compresslevel=self.compresslevel)
                    filtered = [
                        (k, v)
                        for k, v in headers
                        if k.lower() not in (b"content-length", b"content-encoding")
                    ]
                    filtered.append((b"content-encoding", b"gzip"))
                    filtered.append((b"content-length", str(len(compressed)).encode("ascii")))
                    if not any(k.lower() == b"vary" for k, _ in filtered):
                        filtered.append((b"vary", b"Accept-Encoding"))
                    await send({**start_message, "headers": filtered})
                    await send({"type": "http.response.body", "body": compressed, "more_body": False})
                else:
                    await send(start_message)
                    await send({"type": "http.response.body", "body": raw, "more_body": False})
                should_compress = False
                return

            await send(message)

        await self.app(scope, receive, send_wrapper)
