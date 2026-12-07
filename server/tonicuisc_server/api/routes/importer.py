"""从其他音乐 App 导入歌单（当前支持 QQ 音乐公开分享链接）。

接口只做三件事：收链接 → 排队 → 让客户端查进度。真正耗时的「逐首搜索匹配」
在 :mod:`tonicuisc_server.services.importer` 的后台线程里跑，这里不阻塞事件循环。
"""

from __future__ import annotations

from fastapi import APIRouter, HTTPException, Query, Request
from pydantic import BaseModel, Field

from ...services.importer import ImportBusy, ImportManager
from ..deps import current_user, get_service

router = APIRouter()

#: 导入任务表跟着当前 MusicService 走：进程里只有一个服务实例；测试换 service 时自动重建。
_manager: ImportManager | None = None
_manager_owner: object | None = None


def _imports() -> ImportManager:
    global _manager, _manager_owner
    service = get_service()
    if _manager is None or _manager_owner is not service:
        if _manager is not None:
            _manager.shutdown()
        _manager = ImportManager(service.storage, service.search)
        _manager_owner = service
    return _manager


def reset_manager() -> None:
    """测试用：收掉后台线程池和任务表。"""
    global _manager, _manager_owner
    if _manager is not None:
        _manager.shutdown()
    _manager = None
    _manager_owner = None


class QQImportRequest(BaseModel):
    url: str = Field(
        ...,
        min_length=1,
        max_length=1000,
        description="QQ 音乐歌单分享链接（也接受纯数字歌单 id）",
    )
    sources: str | None = Field(None, max_length=200, description="逗号分隔的音源，默认用服务端配置")
    public: bool = Field(False, description="导入出来的歌单是否公开")


def _source_list(sources: str | None) -> list[str] | None:
    if not sources:
        return None
    return [source for source in sources.replace(" ", ",").split(",") if source]


@router.post("/api/import/qq", status_code=202)
async def import_qq(payload: QQImportRequest, request: Request) -> dict:
    """导入一个 QQ 音乐歌单：立即返回任务，客户端轮询 ``GET /api/import/{job_id}``。

    链接必须是 ``y.qq.com`` 的公开歌单（如
    ``https://y.qq.com/n/ryqq_v2/playlist/9659393897``）。私密歌单需要登录，
    这里拿不到，会明确返回任务失败原因。
    """
    user_id = current_user(request)
    try:
        job = _imports().submit(user_id, payload.url, _source_list(payload.sources), public=payload.public)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except ImportBusy as exc:
        raise HTTPException(status_code=429, detail=str(exc), headers={"Retry-After": "10"})
    return {"job": job}


@router.get("/api/import")
async def list_imports(
    request: Request,
    limit: int = Query(20, ge=1, le=100),
) -> dict:
    """最近的导入任务（只返回自己的）。"""
    items = _imports().list_jobs(current_user(request), limit)
    return {"items": items, "total": len(items)}


@router.get("/api/import/{job_id}")
async def import_job(job_id: str, request: Request) -> dict:
    """查进度：``total`` / ``matched`` / ``unmatched`` / ``state`` / ``playlist_id``。"""
    job = _imports().get(job_id, current_user(request))
    if job is None:
        raise HTTPException(status_code=404, detail="导入任务不存在")
    return {"job": job}


@router.delete("/api/import/{job_id}")
async def cancel_import(job_id: str, request: Request) -> dict:
    """取消导入；已经导入的歌曲会留在歌单里。"""
    job = _imports().cancel(job_id, current_user(request))
    if job is None:
        raise HTTPException(status_code=404, detail="导入任务不存在")
    return {"job": job}
