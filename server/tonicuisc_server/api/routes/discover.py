"""推荐 / 听歌统计 / 用户歌单。

鉴权沿用其它路由：``current_user(request)`` 拿账户，没绑账户的设备会被拒。
歌单的可见性判断放在存储层（``get_playlist`` 对非属主的私密歌单返回 ``None``），
路由这层只把 ``None`` 翻成 404——**不泄露"这里有个私密歌单"**。
"""

from __future__ import annotations

import asyncio

from fastapi import APIRouter, HTTPException, Query, Request
from pydantic import BaseModel, Field

from ...core.song_ids import resolve_song_id
from ...services.discover import DiscoverService
from ...services.song_item import meta_to_item
from ..deps import client_key, current_user, get_service
from ..limiters import listen_limiter

router = APIRouter()


def _storage():
    return get_service().storage


def _discover() -> DiscoverService:
    return DiscoverService(_storage())


# ------------------------------------------------------------------ 模型
class ListenReport(BaseModel):
    song_id: str = Field(..., min_length=3, max_length=200)
    #: 这次听了多少秒（客户端在切歌/暂停时上报，服务端封顶 6 小时）
    seconds: int = Field(..., ge=0, le=6 * 3600)


class PlaylistCreate(BaseModel):
    name: str = Field(..., min_length=1, max_length=60)
    description: str = Field("", max_length=300)
    public: bool = False


class PlaylistUpdate(BaseModel):
    name: str | None = Field(None, min_length=1, max_length=60)
    description: str | None = Field(None, max_length=300)
    public: bool | None = None


class PlaylistTrack(BaseModel):
    song_id: str = Field(..., min_length=3, max_length=200)


class PlaylistReorder(BaseModel):
    song_ids: list[str] = Field(..., max_length=1000)


# ------------------------------------------------------------------ 推荐
@router.get("/api/recommend")
async def recommend(
    limit: int = Query(30, ge=1, le=100),
    seed: int | None = Query(None, description="传固定值可以复现同一批；不传就每次不一样"),
) -> dict:
    """全局热门打散后的推荐。**每次刷新都不一样**（除非传同一个 seed）。"""
    return await asyncio.to_thread(_discover().recommend, limit, seed)


@router.get("/api/discover/personal")
async def discover_personal(
    request: Request,
    frequent_limit: int = Query(12, ge=1, le=50),
    daily_limit: int = Query(24, ge=1, le=60),
) -> dict:
    """私人「最近常听 + 每日漫游」（按当前登录账户与当天日期生成）。"""
    user_id = current_user(request)
    return await asyncio.to_thread(
        _discover().personal,
        user_id,
        frequent_limit=frequent_limit,
        daily_limit=daily_limit,
    )


# ------------------------------------------------------------------ 收听上报
@router.post("/api/listen")
async def report_listen(payload: ListenReport, request: Request) -> dict:
    """上报听歌时长：累加全局榜单 + 个人按天/按歌/总计。

    两道闸：**这首歌必须真的在库里**（否则谁都能往榜单里塞字符串，zset 无限膨胀、
    推荐位被垃圾 id 占掉），以及**按设备限速**（不然刷榜成本就是一条循环）。
    """
    user_id = current_user(request)
    device = getattr(request.state, "device", {}) or {}
    allowed, retry_after = listen_limiter.check(f"listen:{device.get('id') or client_key(request)}")
    if not allowed:
        raise HTTPException(
            status_code=429,
            detail=f"上报太频繁，请 {retry_after} 秒后再试",
            headers={"Retry-After": str(retry_after)},
        )
    storage = _storage()
    if not await asyncio.to_thread(storage.known_song, payload.song_id):
        # 客户端只在播放过的歌上报，正常不会走到这里；走到说明 id 是编的
        raise HTTPException(status_code=404, detail="这首歌还没被搜到过")
    recorded = await asyncio.to_thread(storage.record_listen, user_id, payload.song_id, payload.seconds)
    return {
        "recorded": recorded,
        "total_seconds": await asyncio.to_thread(storage.user_listen_total, user_id),
    }


# ------------------------------------------------------------------ 统计
@router.get("/api/stats/heatmap")
async def heatmap(
    request: Request,
    days: int = Query(365, ge=7, le=800),
) -> dict:
    """GitHub 那种贡献热力图：每天一格，值 = 当天听歌秒数。"""
    user_id = current_user(request)
    return await asyncio.to_thread(_discover().heatmap, user_id, days)


@router.get("/api/stats/listen")
async def listen_stats(
    request: Request,
    top: int = Query(5, ge=0, le=50),
) -> dict:
    """个人听歌概览：总时长 / 听过多少天 / 最常听的几首。"""
    user_id = current_user(request)
    return await asyncio.to_thread(_discover().stats, user_id, top)


# ------------------------------------------------------------------ 歌单
@router.get("/api/playlists")
async def my_playlists(request: Request) -> dict:
    user_id = current_user(request)
    items = await asyncio.to_thread(_storage().user_playlists, user_id)
    return {"items": items, "total": len(items)}


@router.post("/api/playlists")
async def create_playlist(payload: PlaylistCreate, request: Request) -> dict:
    user_id = current_user(request)
    return await asyncio.to_thread(
        _storage().create_playlist, user_id, payload.name, payload.description, public=payload.public
    )


# 注意顺序：静态路径必须写在 /{playlist_id} 前面，否则 "search" 会被当成 id
@router.get("/api/playlists/search")
async def search_playlists(
    q: str = Query("", max_length=60),
    limit: int = Query(20, ge=1, le=100),
) -> dict:
    """只在**公开**歌单里按名字搜；空查询返回最新公开歌单。"""
    items = await asyncio.to_thread(_storage().search_public_playlists, q, limit)
    return {"items": items, "total": len(items), "query": q}


@router.get("/api/playlists/{playlist_id}")
async def get_playlist(
    playlist_id: str,
    request: Request,
    with_items: bool = Query(True),
) -> dict:
    user_id = current_user(request)
    playlist = await asyncio.to_thread(
        _storage().get_playlist, playlist_id, viewer_id=user_id, with_items=with_items
    )
    if playlist is None:
        raise HTTPException(status_code=404, detail="歌单不存在或无权访问")
    return playlist


@router.patch("/api/playlists/{playlist_id}")
async def update_playlist(playlist_id: str, payload: PlaylistUpdate, request: Request) -> dict:
    user_id = current_user(request)
    playlist = await asyncio.to_thread(
        _storage().update_playlist,
        user_id,
        playlist_id,
        name=payload.name,
        description=payload.description,
        public=payload.public,
    )
    if playlist is None:
        raise HTTPException(status_code=404, detail="歌单不存在或无权访问")
    return playlist


@router.delete("/api/playlists/{playlist_id}")
async def delete_playlist(playlist_id: str, request: Request) -> dict:
    user_id = current_user(request)
    removed = await asyncio.to_thread(_storage().delete_playlist, user_id, playlist_id)
    if not removed:
        raise HTTPException(status_code=404, detail="歌单不存在或无权访问")
    return {"deleted": True}


@router.post("/api/playlists/{playlist_id}/items")
async def add_playlist_item(playlist_id: str, payload: PlaylistTrack, request: Request) -> dict:
    """往歌单加歌。**快照从服务端自己的库里取**，不信客户端传的内容。"""
    user_id = current_user(request)
    storage = _storage()
    meta = await asyncio.to_thread(storage.song_meta, payload.song_id)
    if not meta:
        raise HTTPException(status_code=404, detail="这首歌还没被搜到过，先搜一次再收藏")
    cover = await asyncio.to_thread(storage.qq_cover_of, payload.song_id)
    item = meta_to_item(resolve_song_id(payload.song_id), meta, qq_cover=cover)
    playlist = await asyncio.to_thread(storage.add_playlist_item, user_id, playlist_id, item)
    if playlist is None:
        raise HTTPException(status_code=404, detail="歌单不存在或无权访问")
    return playlist


@router.put("/api/playlists/{playlist_id}/reorder")
async def reorder_playlist_items(
    playlist_id: str,
    payload: PlaylistReorder,
    request: Request,
) -> dict:
    """拖拽重排歌单内曲目顺序。"""
    user_id = current_user(request)
    playlist = await asyncio.to_thread(
        _storage().reorder_playlist_items, user_id, playlist_id, payload.song_ids
    )
    if playlist is None:
        raise HTTPException(status_code=404, detail="歌单不存在或无权访问")
    return playlist


@router.delete("/api/playlists/{playlist_id}/items/{song_id:path}")
async def remove_playlist_item(playlist_id: str, song_id: str, request: Request) -> dict:
    user_id = current_user(request)
    removed = await asyncio.to_thread(
        _storage().remove_playlist_item, user_id, playlist_id, song_id
    )
    if not removed:
        raise HTTPException(status_code=404, detail="歌单里没有这首歌")
    return {"removed": True}
