"""服务端音频缓存 API：查、取、按需补。

给 lab（win / apple）这类**自己决定用不用缓存**的客户端用。默认播放路径不变
（302 / 直链 / 中转），这四个接口是显式可选的：

    GET  /api/cache/{id}        本地有整首就直接发文件（支持 Range / 206）
    GET  /api/cache?ids=a,b,c   批量问有没有（纯本地，不联网、不触发下载）
    GET  /api/cache/stats       缓存目录现状（设置页 / 诊断用）
    POST /api/cache/{id}        按需补一份（有界池，不抢正在播放的出口）

为什么不让服务端替所有客户端决定：3M 出口的机器上从服务端发文件远慢于客户端
直连 CDN；局域网 / 大带宽部署则正好相反。这个选择留给部署方和客户端。

鉴权和其它 ``/api`` 一样（``X-API-Key``，网页会话也行）。
"""

from __future__ import annotations

import asyncio
import ipaddress
from typing import Any

from fastapi import APIRouter, Query, Request
from fastapi.responses import JSONResponse, Response

from ...core.config import SETTINGS
from ...core.mime import mime_of
from ...services import SongNotFound
from ..deps import get_service
from ..throttled_file import throttled_file_response

router = APIRouter()

#: 一次批量查询最多问多少首。正常一个列表页 20~50 首，200 足够且防止被刷。
MAX_IDS = 200


def _split_ids(raw: str) -> list[str]:
    """逗号 / 空白分隔，去重且保持原顺序。"""
    seen: set[str] = set()
    ids: list[str] = []
    for part in raw.replace(",", " ").split():
        if part and part not in seen:
            seen.add(part)
            ids.append(part)
    return ids[:MAX_IDS]


@router.get("/api/cache/stats")
async def cache_stats() -> dict[str, Any]:
    """缓存目录现状：整首数量、占用字节、上限。

    要全量 stat 一次目录（和按容量淘汰同量级），别在播放前高频调用。
    """
    return await asyncio.to_thread(get_service().cache_stats)


@router.get("/api/cache")
async def cache_check(ids: str = Query("", description="逗号分隔的歌曲 id")) -> dict[str, Any]:
    """批量查询：哪些歌在服务端已经有整首。

    返回三组，语义互斥：

    * ``cached``：``{id, bytes, ext}``，可以直接 ``GET /api/cache/{id}`` 播放；
    * ``missing``：服务端认识这首歌，但本地没有整首；
    * ``unknown``：服务端不认识（歌曲表已裁剪 / id 写错），需要重新搜索。
    """
    wanted = _split_ids(ids)
    if not wanted:
        return {"cached": [], "missing": [], "unknown": []}
    service = get_service()

    def work() -> dict[str, Any]:
        batch_fn = getattr(service, "cached_info_batch", None)
        if callable(batch_fn):
            return batch_fn(wanted)
        cached: list[dict[str, Any]] = []
        missing: list[str] = []
        unknown: list[str] = []
        for song_id in wanted:
            try:
                info = service.cached_info(song_id)
            except SongNotFound:
                unknown.append(song_id)
                continue
            if info is None:
                missing.append(song_id)
                continue
            path, size = info
            cached.append({"id": song_id, "bytes": size, "ext": path.suffix.lstrip(".").lower()})
        return {"cached": cached, "missing": missing, "unknown": unknown}

    return await asyncio.to_thread(work)


@router.post("/api/cache/{item_id:path}")
async def cache_fill(item_id: str) -> Response:
    """按需补一份缓存，**不等待下载完成**。

    * ``202 {"status": "queued"}``：已排队；
    * ``200 {"status": "cached"}``：本地已经有整首，不用补；
    * ``409 {"status": "busy"}``：正在中转播放流（或进程正在退出），
      过几秒再来；3M 出口的机器上这是故意的——补缓存不该抢播放带宽；
    * ``404 {"status": "unknown"}``：歌曲不存在或已过期。

    并发上限是 ``TONICUISC_CACHE_PLAYBACK_WORKERS``，同一首歌由下载锁去重。
    """
    status = await asyncio.to_thread(get_service().fill_cache_async, item_id)
    if status == "unknown":
        return JSONResponse(
            {"status": status, "detail": "歌曲不存在或已过期，请重新搜索"},
            status_code=404,
        )
    if status == "busy":
        return JSONResponse(
            {"status": status, "detail": "正在中转播放流，稍后再试"},
            status_code=409,
            headers={"Retry-After": "5"},
        )
    if status == "cached":
        return JSONResponse({"status": status}, status_code=200)
    return JSONResponse({"status": status}, status_code=202)


def _is_local_client(request: Request) -> bool:
    """本机 / 局域网直连不限速，仅对外网客户端应用 4 MB/s 带宽保护。"""
    raw = ""
    if SETTINGS.trust_proxy:
        forwarded = request.headers.get("x-forwarded-for") or ""
        if forwarded:
            raw = forwarded.split(",")[0].strip()
    if not raw and request.client:
        raw = request.client.host or ""
    if not raw:
        return False
    try:
        addr = ipaddress.ip_address(raw)
        return addr.is_loopback or addr.is_private
    except ValueError:
        return False


@router.api_route("/api/cache/{item_id:path}", methods=["GET", "HEAD"])
async def cache_audio(item_id: str, request: Request) -> Response:
    """把缓存里的整首发出去（支持 Range / 206）。

    未命中返回 404，``reason`` 区分两种情况：``not-cached``（去走直链或中转）
    和 ``unknown``（这首歌服务端已经不认识，得重新搜索）。

    支持 ``HEAD``：只回头不传体，客户端可以低成本确认「有没有」，不用先拉一段
    音频再放弃。命中时带 ``X-Tonicuisc-Stream: cache``（和 ``/api/stream`` 的标识
    一致）和 ``X-Tonicuisc-Cached: 1``；``Cache-Control`` 给 7 天——文件名是内容
    哈希，服务端淘汰了也不影响客户端手里的副本。
    """
    service = get_service()
    try:
        info = await asyncio.to_thread(service.cached_info, item_id)
    except SongNotFound:
        return JSONResponse(
            {"detail": "歌曲不存在或已过期，请重新搜索", "reason": "unknown", "id": item_id},
            status_code=404,
            headers={"X-Tonicuisc-Cached": "0"},
        )
    if info is None:
        return JSONResponse(
            {"detail": "本地没有缓存这首歌", "reason": "not-cached", "id": item_id},
            status_code=404,
            headers={"X-Tonicuisc-Cached": "0"},
        )
    path, _size = info
    rate_bytes = 0.0 if _is_local_client(request) else max(SETTINGS.cache_rate_limit_mb, 0.0) * 1024 * 1024
    return throttled_file_response(
        path,
        request,
        media_type=mime_of(path),
        headers={
            "Accept-Ranges": "bytes",
            "X-Tonicuisc-Stream": "cache",
            "X-Tonicuisc-Cached": "1",
            "Cache-Control": "private, max-age=604800",
        },
        rate_bytes=rate_bytes,
    )
