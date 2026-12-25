"""增强歌词服务：缓存、后台抓取、降级。

一次请求的语义和封面一样，是「有结论才返回」：

* ``ready: true``  —— 结构化逐字歌词；
* ``ready: false`` —— 还没查完 / 没找到，客户端稍后再问。

抓取跑在独立线程池里，不阻塞播放页的请求；同一首歌同时只跑一个任务。
"""

from __future__ import annotations

import asyncio
import threading
from concurrent.futures import Future, ThreadPoolExecutor
from typing import Any

from ..core.logging import timing_log
from ..core.song_ids import resolve_song_id
from ..storage.lyrics import LYRIC_MISS_TTL_SECONDS, LYRIC_TTL_SECONDS
from .models import EnhancedLyrics
from .providers import KugouProvider, LyricsProvider

NOT_READY: dict[str, Any] = {"format": "enhanced", "ready": False}


class LyricService:
    def __init__(
        self,
        storage: Any,
        providers: list[LyricsProvider] | None = None,
        *,
        max_workers: int = 2,
    ) -> None:
        self.storage = storage
        self.providers: list[LyricsProvider] = providers or [KugouProvider()]
        self._pool = ThreadPoolExecutor(max_workers=max(max_workers, 1), thread_name_prefix="lyric")
        self._inflight: dict[str, Future[Any]] = {}
        self._lock = threading.Lock()

    # ------------------------------------------------------------------ 对外
    def enhanced(self, item_id: str, song: Any) -> dict[str, Any]:
        """取增强歌词；没有就排后台任务并返回 ``ready: false``。"""
        cached = self.storage.load_lyrics(item_id)
        if cached is not None:
            return NOT_READY if cached.get("empty") else cached
        self._schedule(item_id, song)
        return dict(NOT_READY)

    async def enhanced_async(
        self, item_id: str, song: Any, *, wait_seconds: float = 1.5
    ) -> dict[str, Any]:
        """异步短等版：未命中缓存时最多等 ``wait_seconds`` 秒后台任务完成，直接首包返回。

        绝大多数 KRC 在 0.3~0.9 秒内就能拉完解析好，短等一次即可彻底省掉客户端 2 秒轮询空等；
        超时则返回 ``ready: false``，后台任务继续跑完并落 Redis。
        """
        cached = await asyncio.to_thread(self.storage.load_lyrics, item_id)
        if cached is not None:
            return dict(NOT_READY) if cached.get("empty") else cached
        future = self._schedule(item_id, song)
        if wait_seconds > 0:
            try:
                payload = await asyncio.wait_for(asyncio.shield(asyncio.wrap_future(future)), timeout=wait_seconds)
                if isinstance(payload, dict) and payload.get("lines"):
                    return payload
            except (asyncio.TimeoutError, Exception):
                pass
        return dict(NOT_READY)

    def prepare(self, item_id: str, song: Any) -> dict[str, Any]:
        """同步抓一次（测试 / 预热用），成功返回结构化结果。"""
        payload = self._fetch(item_id, song)
        return payload or dict(NOT_READY)

    def close(self) -> None:
        self._pool.shutdown(wait=False, cancel_futures=True)

    def inflight(self) -> int:
        with self._lock:
            return sum(1 for future in self._inflight.values() if not future.done())

    # ------------------------------------------------------------------ 内部
    def _schedule(self, item_id: str, song: Any) -> Future[Any]:
        canonical = resolve_song_id(item_id)
        with self._lock:
            running = self._inflight.get(canonical)
            if running is not None and not running.done():
                return running
            future = self._pool.submit(self._fetch, canonical, song)
            self._inflight[canonical] = future
        future.add_done_callback(lambda _: self._forget(canonical))
        return future

    def _forget(self, item_id: str) -> None:
        with self._lock:
            self._inflight.pop(item_id, None)

    def _fetch(self, item_id: str, song: Any) -> dict[str, Any] | None:
        for provider in self.providers:
            try:
                lyrics: EnhancedLyrics | None = provider.fetch(song)
            except Exception as exc:  # 单个源挂掉不能影响下一个源
                timing_log(f"[lyric] {provider.name} 失败（换下一个源）: {type(exc).__name__}: {exc}")
                continue
            if lyrics is None or not lyrics.lines:
                continue
            payload = lyrics.to_dict()
            try:
                self.storage.save_lyrics(item_id, payload, LYRIC_TTL_SECONDS)
            except Exception as exc:  # 缓存写失败不影响这次返回
                timing_log(f"[lyric] 写缓存失败（忽略）: {exc}")
            return payload
        try:
            self.storage.save_lyrics(item_id, {"empty": True}, LYRIC_MISS_TTL_SECONDS)
        except Exception:
            pass
        return None
