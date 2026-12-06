"""搜索结果里用 QQ 音乐的专辑封面（咪咕 / 酷我的封面经常糊）。

分工是这样的：

* **搜索不等封面**：QQ 一次要 3~4 秒，塞进搜索响应里会让「5 秒出列表」变成十几秒。
  搜索一返回就把这批歌丢给常驻的封面线程池，在**后台**并发查好写进 Redis。
* **命中缓存的封面直接写进搜索结果**：所以重复搜同一个词，列表第一帧就是 QQ 封面。
* **``/api/covers`` 和后台预热带的是同一批任务**（``_submit_cover`` 按歌曲 id 去重），
  所以 App 渲染完列表来问封面时，要么已经好了、要么就等同一批正在跑的请求，
  绝不会对同一首歌问两遍 QQ。
"""

from __future__ import annotations

import asyncio
import time
from concurrent.futures import Future, ThreadPoolExecutor
from typing import TYPE_CHECKING, Any

from ..core.config import SETTINGS
from ..core.logging import timing_log
from ..core.song_ids import resolve_song_id
from .qqmusic import search_cover as qq_cover

if TYPE_CHECKING:
    from ..storage import Storage


class ArtworkMixin:
    """宿主需要提供：``storage``、``_cover_lock``、``_cover_jobs``、``_cover_pool``。"""

    if TYPE_CHECKING:
        storage: Storage
        _cover_lock: Any
        _cover_jobs: dict[str, Future[str | None]]
        _cover_pool: ThreadPoolExecutor | None

    # ------------------------------------------------------------------ 对外
    def prewarm_covers(self, items: list[dict[str, Any]]) -> int:
        """搜索刚返回时调用：填上已缓存的封面，剩下的丢后台并发查。

        返回「还需要问 QQ」的条数（只用于日志）。**不阻塞**。
        """
        pending = self.apply_cached_covers(items)
        for item in pending:
            self._submit_cover(item["id"], str(item.get("name") or ""), str(item.get("singers") or ""))
        return len(pending)

    def apply_cached_covers(self, items: list[dict[str, Any]]) -> list[dict[str, Any]]:
        """把已经查过的 QQ 封面填进 item（纯本地，几毫秒），返回还没查过的那些。"""
        if not items or not SETTINGS.qq_cover:
            return []
        states = self._cover_states([item["id"] for item in items])
        pending: list[dict[str, Any]] = []
        for item in items:
            state = states.get(item["id"])
            if state:
                item["cover_url"] = state
            elif state is None:
                pending.append(item)  # None = 还没查过；'' = 查过但没有，保持音源原图
        return pending

    def covers(self, item_ids: list[str]) -> dict[str, str]:
        """按需补封面（**同步**版，测试 / 后台任务用；``/api/covers`` 走 async 版）。

        返回每个 id 能用的最好封面（QQ 优先，其次音源原图）。

        **只返回有结论的 id**（含空串 = 查过、确实没有更好的）；没出现的 id 表示
        「还在查 / 这次没查成」，客户端会过几秒再来问——所以调用方别把缺席当「没有」。

        查过的结果落 Redis（'' = 查过没有），同一首歌只真的查一次；
        正在后台预热的那批会被这里「接住」，不会重复请求 QQ。
        元信息一次 pipeline 取回来（以前每个 id 两次往返，200 个就是 400 次）。
        """
        started = time.perf_counter()
        found, waiting = self.covers_prepare(item_ids)
        if not waiting:
            return found
        deadline = started + max(SETTINGS.qq_cover_wait, 0)
        undecided: list[tuple[str, str]] = []
        for item_id, original, future in waiting:
            try:
                url = future.result(timeout=max(deadline - time.perf_counter(), 0.01))
            except Exception:
                url = None  # 到点了还没跑完
            if url:
                found[item_id] = url
            else:
                undecided.append((item_id, original))
        self._finish_covers(found, undecided, item_ids, len(waiting), started)
        return found

    async def covers_async(self, item_ids: list[str]) -> dict[str, str]:
        """``covers()`` 的异步版：等任务时把控制权还给事件循环。

        以前 ``/api/covers`` 是 ``asyncio.to_thread(service.covers, ids)``：等 QQ
        （最长 25 秒）的整段时间都占着线程池里的一个 worker，几个客户端同时刷列表
        就能把 64 个线程耗掉一大半。这里改成 await 那些 future，线程只在真正发
        HTTP 时被占用。
        """
        if not item_ids:
            return {}
        started = time.perf_counter()
        found, waiting = await asyncio.to_thread(self.covers_prepare, item_ids)
        if not waiting:
            return found
        deadline = started + max(SETTINGS.qq_cover_wait, 0)
        undecided: list[tuple[str, str]] = []
        for item_id, original, future in waiting:
            remaining = max(deadline - time.perf_counter(), 0.01)
            try:
                # shield：到点只放弃「等」，别去取消那个还在跑的 QQ 查询——
                # 它跑完会自己落库，下次就直接命中了。
                url = await asyncio.wait_for(asyncio.shield(asyncio.wrap_future(future)), timeout=remaining)
            except Exception:
                url = None
            if url:
                found[item_id] = url
            else:
                undecided.append((item_id, original))
        if undecided:
            states = await asyncio.to_thread(self._cover_states, [item_id for item_id, _ in undecided])
            for item_id, original in undecided:
                if states.get(item_id) is not None:
                    found[item_id] = original
        timing_log(
            f"/api/covers: {len(item_ids)} 个 id，要查 {len(waiting)} 首 / "
            f"耗时 {time.perf_counter() - started:.2f}s"
        )
        return found

    def covers_prepare(self, item_ids: list[str]) -> tuple[dict[str, str], list[tuple[str, str, Future[str | None]]]]:
        """把「能直接给答案的」和「要等 QQ 的」分开（只碰 Redis，不阻塞）。"""
        found: dict[str, str] = {}
        waiting: list[tuple[str, str, Future[str | None]]] = []
        if not item_ids:
            return found, waiting
        metas = self.storage.songs_meta(item_ids[:200])
        for item_id in item_ids[:200]:
            meta = metas.get(item_id)
            if meta is None:
                continue
            original = str(meta.get("cover_url") or "")
            if not SETTINGS.qq_cover:
                if original:
                    found[item_id] = original
                continue
            state = meta.get("qq_cover")
            if state:
                found[item_id] = state
            elif state == "":
                # QQ 没有 → 音源原图兜底；原图也没有就给**空串**（= 查过了、确实没有），
                # 别省略：省略在新契约里是「还没定论」，客户端会一直重问
                found[item_id] = original
            else:
                waiting.append(
                    (
                        item_id,
                        original,
                        self._submit_cover(item_id, str(meta.get("name") or ""), str(meta.get("singers") or "")),
                    )
                )
        return found, waiting

    def _finish_covers(
        self,
        found: dict[str, str],
        undecided: list[tuple[str, str]],
        item_ids: list[str],
        waiting: int,
        started: float,
    ) -> None:
        if undecided:
            # 这次没拿到定论的，再看一眼缓存：落库了 = 有结论（QQ 没有 → 原图，原图也没有
            # 就是空串）；没落库 = 还在跑 / 这次真失败 → **一个字都不返回**。
            # 返回值的语义是「有 key = 结论，没 key = 待定」：旧实现这里会把音源原图
            # 塞回去，客户端把原图当成结论记死，QQ 封面就永远换不上了。
            states = self._cover_states([item_id for item_id, _ in undecided])
            for item_id, original in undecided:
                if states.get(item_id) is not None:
                    found[item_id] = original
        timing_log(
            f"/api/covers: {len(item_ids)} 个 id，要查 {waiting} 首 / "
            f"耗时 {time.perf_counter() - started:.2f}s"
        )

    # ------------------------------------------------------------------ 内部
    def _cover_states(self, item_ids: list[str]) -> dict[str, str | None]:
        try:
            return self.storage.qq_covers_for(item_ids)
        except Exception:  # 缓存读不到就当没有，照常往下走
            return {}

    def _cover_executor(self) -> ThreadPoolExecutor:
        """常驻的封面线程池：搜索预热和 /api/covers 共用它，才能互相接住。"""
        pool = self._cover_pool
        if pool is None:
            with self._cover_lock:
                pool = self._cover_pool
                if pool is None:
                    pool = ThreadPoolExecutor(
                        max_workers=max(SETTINGS.qq_cover_threads, 1), thread_name_prefix="qqcover"
                    )
                    self._cover_pool = pool
        return pool

    def _submit_cover(self, item_id: str, name: str, singers: str) -> Future[str | None]:
        """同一首歌只排一次队：已经在跑就返回同一个 future。"""
        canonical = resolve_song_id(item_id)
        with self._cover_lock:
            running = self._cover_jobs.get(canonical)
            if running is not None and not running.done():
                return running
            if len(self._cover_jobs) > 512:  # 顺手清掉已完成的，别无限长
                for key in [key for key, future in self._cover_jobs.items() if future.done()]:
                    self._cover_jobs.pop(key, None)
            future = self._cover_executor().submit(self._lookup_cover, item_id, name, singers)
            self._cover_jobs[canonical] = future
            return future

    def _lookup_cover(self, item_id: str, name: str, singers: str) -> str | None:
        """真去问一次 QQ 并落库（跑在封面线程池里）。

        **网络失败不落库**：落库等于宣布「查过了、没有」，这首歌以后就再也不查，
        永远只剩音源的糊图（qqmusic 的注释和 README 都承诺过会重试）。
        """
        try:
            url = qq_cover(name, singers)
        except Exception as exc:  # CoverLookupError，以及任何没预料到的异常
            # 关键是**不写缓存**，所以这里不区分异常类型
            timing_log(f"QQ 封面查询失败（不写缓存，下次重试）{item_id}: {type(exc).__name__}: {exc}")
            return None
        try:
            self.storage.set_qq_cover(item_id, url)
        except Exception:
            pass  # 落库失败不影响这次返回
        return url

    def cover_inflight(self) -> int:
        """给诊断用：当前有多少首歌正在查封面。"""
        with self._cover_lock:
            return sum(1 for future in self._cover_jobs.values() if not future.done())

    def close_cover_pool(self) -> None:
        """退出前收掉封面线程池。

        ``ThreadPoolExecutor`` 在解释器退出时会 **join 队列里所有任务**，
        每个封面查询 timeout 6s，Ctrl+C 时队列里堆几百个就得干等两分多钟
        （这时 Redis 已经关了，任务全在报错，却还得排着队跑完）。
        """
        with self._cover_lock:
            pool, self._cover_pool = self._cover_pool, None
            self._cover_jobs.clear()
        if pool is not None:
            pool.shutdown(wait=False, cancel_futures=True)
