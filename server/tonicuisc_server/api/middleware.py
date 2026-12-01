"""HTTP 中间件：网页会话 → 鉴权闸门 → 访问日志。

三个都要用 ``app.middleware("http")`` 注册；**注册顺序决定嵌套顺序**，
``access_log`` 后注册 → 在最外层 → 连 401 的响应也会被记一行耗时。
"""

from __future__ import annotations

import asyncio
import time

from fastapi import Request
from fastapi.responses import JSONResponse

from ..auth import API_KEY_HEADER, PUBLIC_PATHS
from ..web.sessions import SESSION_COOKIE, SESSIONS
from .deps import get_auth


async def web_session(request: Request, call_next):
    """把网页 Cookie 换成 ``X-API-Key``。

    网页播放器由 Python 自己托管（见 ``api/routes/site.py``），所以这里不用再反代：
    浏览器只带一个 HttpOnly 会话 Cookie，设备 key 留在服务端内存，鉴权闸门照常
    从请求头里拿 key。**必须在 :func:`auth_guard` 外面**（后注册），否则改写发生在
    鉴权之后，等于没做。
    """
    if not request.headers.get(API_KEY_HEADER):
        session = SESSIONS.get(request.cookies.get(SESSION_COOKIE))
        if session is not None and session.api_key:
            headers = [(key, value) for key, value in request.scope["headers"] if key.lower() != b"x-api-key"]
            headers.append((API_KEY_HEADER.encode(), session.api_key.encode()))
            request.scope["headers"] = headers
    return await call_next(request)


async def auth_guard(request: Request, call_next):
    """除 PUBLIC_PATHS 外，所有 ``/api`` 请求都要带设备 key。"""
    auth = get_auth()
    path = request.url.path
    if auth.enabled and path.startswith("/api") and path not in PUBLIC_PATHS:
        device = await asyncio.to_thread(auth.verify, request.headers.get(API_KEY_HEADER))
        if device is None:
            return JSONResponse({"detail": "未授权：请先在 App 里配对设备"}, status_code=401)
        request.state.device = device
    return await call_next(request)


async def access_log(request: Request, call_next):
    """给每个 ``/api`` 请求打一行耗时日志：``[access] GET /api/search 200 5.482s``。

    **只打路径、不打 query**：``/api/device/status`` 的 ``poll_secret`` 不能进日志。

    计时等**最后一个字节**发完再打。以前在 ``call_next`` 返回时就打，那只是
    响应头生成的时间：``/api/stream`` 中转一首歌要几十秒，日志里却永远显示
    0.02s，排查「中转为什么慢」时会被它带偏。

    注意 ``BaseHTTPMiddleware`` 返回的是它自己的 ``_StreamingResponse``，
    所以这里不能用 ``isinstance(..., StreamingResponse)`` 判断——它对所有响应
    都成立。统一包一层 body，谁真在流式发送，耗时自然就是真实的那一段。
    """
    started = time.perf_counter()
    response = await call_next(request)
    path = request.url.path
    if not path.startswith("/api"):
        return response

    def log() -> None:
        elapsed = time.perf_counter() - started
        print(f"[access] {request.method} {path} {response.status_code} {elapsed:.3f}s", flush=True)

    body = getattr(response, "body_iterator", None)
    if body is None:  # 理论上不会发生：不是流式桥接响应
        log()
        return response

    async def timed_body():
        try:
            async for chunk in body:
                yield chunk
        finally:
            # 客户端中途断开也会走到这里（GeneratorExit），此时的耗时仍是真实的
            log()

    response.body_iterator = timed_body()
    return response
