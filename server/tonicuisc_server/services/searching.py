"""搜索、分页、歌手页。

搜索结果缓存按「关键词 + 音源」存在 **Redis** 里（默认 24 小时），所以服务重启
之后同一个关键词依然秒回，不会又去联网搜一遍。缓存里条数不够（翻页要更多）才重新抓。

**软刷新**：App 每次搜索都会带 ``refresh=true``。真按「强制刷新」办，同一个词每搜一次
都要联网 5 秒。所以这里的规则是：缓存比 ``TONICUISC_SEARCH_SOFT_TTL``（默认 10 分钟）
新就直接返回（几十毫秒），同时在后台重新搜一遍把缓存更新掉；只有缓存实在太旧、
或者压根没有，才阻塞着真去搜。
"""

from __future__ import annotations

import threading
import time
from concurrent.futures import ThreadPoolExecutor
from typing import TYPE_CHECKING, Any

from ..core.config import SETTINGS, resolve_sources
from ..core.logging import timing_log
from ..core.mime import is_playable_ext
from ..core.text import split_artists
from ..core.locks import bounded_lock
from .kuwo_fast import _is_unwanted_variant
from .netease_fast import fast_search_netease
from .song_item import song_to_item

if TYPE_CHECKING:
    from ..storage import Storage

#: 后台「软刷新」同时跑几个
REVALIDATE_WORKERS = 2
#: 同时排队的软刷新任务上限（再多就直接放弃：反正下次搜索还会触发）
MAX_REVALIDATING = 8
#: 多久跑一次「歌曲表裁剪」（这是全库 SCAN，绝不能放在搜索请求里）
SONG_PRUNE_INTERVAL = 600.0


class SearchMixin:
    """宿主需要提供：``storage``、``_songs``、``_search_locks``、``_locks_guard``、
    ``_revalidating``，以及 ``_remember()`` / ``prewarm_covers()`` / ``_search_selected()``。"""

    if TYPE_CHECKING:
        storage: Storage
        _search_locks: Any
        _revalidating: set[tuple[str, tuple[str, ...]]]

    # ------------------------------------------------------------------ search
    def search(
        self,
        keyword: str,
        sources: list[str] | None = None,
        limit: int | None = None,
        refresh: bool = False,
        allow_short: bool = False,
        warm_covers: bool = True,
    ) -> list[dict[str, Any]]:
        """``allow_short``：缓存条数不够时也先返回（首页用），后台再补全。

        翻页时必须为 False —— 少了就得真去搜，不然这一页会是空的。

        ``warm_covers=False``：只搜索、不排队查 QQ 封面（歌单导入用：一次导入
        几十首，每首再预热门 10 张封面会把 QQ 打爆，而且导入自己会写封面）。
        """
        keyword = keyword.strip()
        if not keyword:
            return []
        selected = resolve_sources(sources) if sources else resolve_sources(SETTINGS.sources)
        key = (keyword.lower(), tuple(sorted(selected)))
        need = limit or 0

        cached = self._cached_search(key, need, allow_short=allow_short)
        if cached is not None:
            short = bool(need) and len(cached) < need
            if short or refresh:
                # App 每次都发 refresh=true → 软刷新：先给现在这份，后台偷偷更新
                if short:
                    timing_log(f"search '{keyword}' -> 缓存偏少（{len(cached)}/{need}），先给这些，后台补全")
                elif self._cache_stale(key):
                    timing_log(f"search '{keyword}' -> 缓存超过 {SETTINGS.search_soft_ttl}s，不再软刷新")
                    cached = None  # 太旧了，老老实实重搜
                else:
                    timing_log(f"search '{keyword}' -> 命中缓存（软刷新，{SETTINGS.search_soft_ttl}s 内不重搜）")
                if cached is not None:
                    self._revalidate_async(keyword, selected, key, limit)
                    return cached
            else:
                timing_log(f"search '{keyword}' -> 命中缓存（要 {need or '全部'} 条, 拿到 {len(cached)}）")
                return cached

        # 同一个关键词并发进来时只查一次，其余的等结果。
        with self._search_lock(key):
            cached = self._cached_search(key, need, allow_short=allow_short)
            if cached is not None and (not refresh or not self._cache_stale(key)):
                timing_log(f"search '{keyword}' -> 命中缓存（并发等待后）")
                return cached
            timing_log(f"search '{keyword}' -> 缓存不够/没有，真的去搜（要 {need or SETTINGS.search_size} 条）")
            items = self._search_sources(keyword, set(selected), limit, warm_covers=warm_covers, background=not warm_covers)
            self._save_cache(key, items)
            return [dict(item) for item in items]

    def _revalidate_async(
        self,
        keyword: str,
        selected: list[str],
        key: tuple[str, tuple[str, ...]],
        limit: int | None,
    ) -> None:
        """后台重新搜一遍更新缓存：同一个关键词同时只跑一个，失败了下次再说。

        跑在**有界的线程池**里（以前是每个关键词裸开一个 ``threading.Thread``，
        几十个关键词就是几十个线程一起挂在音源锁上排队，纯耗资源）。
        """
        with self._locks_guard:
            if key in self._revalidating or len(self._revalidating) >= MAX_REVALIDATING:
                return
            self._revalidating.add(key)

        def work() -> None:
            started = time.perf_counter()
            try:
                with self._search_lock(key):
                    items = self._search_sources(keyword, set(selected), limit, record=False, background=True)
                    self._save_cache(key, items)
                timing_log(
                    f"search '{keyword}' -> 后台刷新完成（{len(items)} 条 / {time.perf_counter() - started:.2f}s）"
                )
            except Exception as exc:  # 后台失败不能影响任何请求
                timing_log(f"search '{keyword}' -> 后台刷新失败（忽略）: {exc}")
            finally:
                with self._locks_guard:
                    self._revalidating.discard(key)

        try:
            self._revalidate_executor().submit(work)
        except RuntimeError:  # 池已关闭（进程正在退出）
            with self._locks_guard:
                self._revalidating.discard(key)

    def _revalidate_executor(self) -> ThreadPoolExecutor:
        """软刷新专用线程池（懒建，退出时由 ``close_search_pool`` 收掉）。"""
        pool = getattr(self, "_revalidate_pool", None)
        if pool is not None:
            return pool
        with self._locks_guard:
            pool = getattr(self, "_revalidate_pool", None)
            if pool is None:
                pool = ThreadPoolExecutor(
                    max_workers=REVALIDATE_WORKERS, thread_name_prefix="research"
                )
                self._revalidate_pool = pool
        return pool

    def close_search_pool(self) -> None:
        """退出前收掉软刷新线程池（别让排队的搜索拖住解释器退出）。"""
        with self._locks_guard:
            pool = getattr(self, "_revalidate_pool", None)
            self._revalidate_pool = None
            self._revalidating.clear()
        if pool is not None:
            pool.shutdown(wait=False, cancel_futures=True)

    def _prune_songs_async(self) -> None:
        """把「歌曲表裁剪」挪到后台：它是全库 SCAN，塞在搜索请求里会白等几百毫秒。"""
        now = time.time()
        with self._locks_guard:
            if now - float(getattr(self, "_last_song_prune", 0.0)) < SONG_PRUNE_INTERVAL:
                return
            self._last_song_prune = now

        def work() -> None:
            try:
                removed = self.storage.prune_songs()
                if removed:
                    timing_log(f"歌曲表裁剪：清掉 {removed} 首")
            except Exception as exc:
                timing_log(f"歌曲表裁剪失败（忽略）: {exc}")

        threading.Thread(target=work, name="prune-songs", daemon=True).start()

    def _cache_stale(self, key: tuple[str, tuple[str, ...]]) -> bool:
        """缓存比「软刷新」窗口还旧（或者查不到年龄）就算过期。"""
        try:
            age = self.storage.search_cache_age(key)
        except Exception:
            return True
        return age is None or age > max(SETTINGS.search_soft_ttl, 0)

    def _save_cache(self, key: tuple[str, tuple[str, ...]], items: list[dict[str, Any]]) -> None:
        try:
            self.storage.save_search_cache(key, items)
        except Exception as exc:  # Redis 出问题也不能让搜索本身失败
            timing_log(f"搜索结果写缓存失败（忽略）: {exc}")

    def _cached_search(
        self,
        key: tuple[str, tuple[str, ...]],
        need: int,
        allow_short: bool = False,
    ) -> list[dict[str, Any]] | None:
        """缓存里够多就直接切片；不够多返回 None 让调用方重新搜（``allow_short`` 时也给）。"""
        try:
            items = self.storage.load_search_cache(key)
        except Exception as exc:  # 缓存读不到就当没有，照常联网搜
            timing_log(f"搜索结果读缓存失败（忽略）: {exc}")
            return None
        if items is None:
            return None
        # 过滤历史缓存里可能残留的非标准/加密格式（如 .mflac）
        items = [item for item in items if is_playable_ext(item.get("ext"))]
        if not items:
            return None
        if need and len(items) < need and not allow_short:
            return None
        page = items if not need else items[:need]
        # 缓存里存的是「搜到那一刻」的封面快照。QQ 封面是后台异步补的，补完只会写
        # `qcover`，不会回头改已经存下的搜索结果；不在这里重叠一次的话，缓存命中
        # （尤其是 App 重启后）就会一直拿到音源原图，控制中心也跟着锁死原图。
        self.apply_cached_covers(page)
        return page

    def search_page(
        self,
        keyword: str,
        sources: list[str] | None = None,
        offset: int = 0,
        limit: int | None = None,
        refresh: bool = False,
    ) -> dict[str, Any]:
        """分页搜索：客户端滑到底就要下一页，同一关键词不会重复给同一首。"""
        offset = max(offset, 0)
        size = SETTINGS.search_page_size if limit is None else max(1, min(limit, 100))
        need = min(offset + size, SETTINGS.search_max)
        started = time.perf_counter()
        # 首页：缓存里少几条也先给（别为了凑满一页让用户干等联网）；
        # 翻页：少了必须真去搜，不然这一页是空的。
        items = self.search(
            keyword, sources=sources, limit=need, refresh=refresh, allow_short=(offset == 0)
        )
        page = items[offset : offset + size]
        timing_log(f"search_page offset={offset} limit={size} -> 返回 {len(page)} 条 / 合计 {time.perf_counter() - started:.2f}s")
        return {
            "items": page,
            "offset": offset,
            "limit": size,
            "total": len(items),
            # 这一页有内容、而且还没抓到上限 → 客户端可以继续要下一页。
            # 别用「这一页是不是满的」判断：首页为了让用户少等，允许缓存不足就先返回
            # （allow_short），那样 has_more 会恒为 False，用户再也翻不动了；
            # 真没货时下一页自然会拿到空页，那时再收手。
            "has_more": bool(page) and need < SETTINGS.search_max,
        }

    def _search_lock(self, key: tuple[str, tuple[str, ...]]) -> threading.Lock:
        return bounded_lock(self._search_locks, self._locks_guard, key)

    def _search_sources(
        self,
        keyword: str,
        wanted: set[str],
        limit: int | None,
        *,
        record: bool = True,
        warm_covers: bool = True,
        background: bool = False,
    ) -> list[dict[str, Any]]:
        source_started = time.perf_counter()
        self._prune_search_dirs()
        results = self._search_selected(keyword, wanted, limit, background=background)
        source_elapsed = time.perf_counter() - source_started

        items: list[dict[str, Any]] = []
        seen: set[str] = set()
        skipped_ext = 0
        # 多音源结果按位次交替合并（避免排在后面的音源第 1 名原唱被前一个音源的翻唱挤出首屏）
        buckets: list[list[Any]] = []
        for source_name, songs in results.items():
            if source_name not in wanted:
                continue
            if songs:
                buckets.append(list(songs))
        max_len = max((len(b) for b in buckets), default=0)
        for idx in range(max_len):
            for bucket in buckets:
                if idx >= len(bucket):
                    continue
                song = bucket[idx]
                try:
                    item = song_to_item(song)
                except Exception:  # 单条坏数据不能拖垮整次搜索
                    continue
                if item["id"] in seen or not item["ext"]:
                    continue
                if not is_playable_ext(item["ext"]):
                    skipped_ext += 1
                    continue
                seen.add(item["id"])
                self._remember(song)
                items.append(item)
        if skipped_ext:
            timing_log(f"search '{keyword}' -> 已过滤 {skipped_ext} 条非标准/加密音频结果")

        # 仅当主音源（酷我）没搜到或前 3 条全是翻唱/DJ/二创时，才按需向网易云补原唱，避免正常搜歌出重复双份结果
        if "NeteaseMusicClient" not in wanted and self._needs_netease_original(keyword, items):
            supplemented = self._supplement_netease_originals(keyword, items, seen)
            if supplemented:
                items = supplemented + items
                timing_log(f"search '{keyword}' -> 主音源前排无原唱，已从网易云补入 {len(supplemented)} 条原版")

        if limit:
            items = items[:limit]

        # 搜索不等封面：先把音源原图返回，同时把这批歌丢给后台线程池并发查 QQ 封面。
        # 已经查过的（Redis 里有）直接写进结果，所以重复搜同一个词第一帧就是 QQ 封面。
        warmed = self.prewarm_covers(items) if warm_covers else 0
        timing_log(
            f"search '{keyword}' -> {len(items)} 条 | 音源 {source_elapsed:.2f}s "
            f"| 合计 {time.perf_counter() - source_started:.2f}s"
            f"（封面：{len(items) - warmed} 张已就绪，{warmed} 张后台预热中）"
        )
        # 只有用户真的搜了一次才算搜索历史：后台软刷新也记的话，
        # /api/history 的次数会虚高，还会把 500 条历史窗口顶掉（连带每轮都全量裁剪歌曲）
        if record:
            self.storage.record_search(keyword, sorted(wanted), [item["id"] for item in items])
            # 「歌曲表封顶」是全库 SCAN，扔后台去跑（有节流），别堵在这次搜索里
            self._prune_songs_async()
        return items

    @staticmethod
    def _needs_netease_original(keyword: str, items: list[dict[str, Any]]) -> bool:
        """判断主音源前 3 条是否已包含非翻唱/非 DJ 的原版结果。"""
        if not items:
            return True
        kw = keyword.strip()
        for item in items[:3]:
            name = str(item.get("name") or "")
            singers = str(item.get("singers") or "")
            if name and not _is_unwanted_variant(kw, name, singers):
                return False
        return True

    def _supplement_netease_originals(
        self,
        keyword: str,
        existing_items: list[dict[str, Any]],
        seen_ids: set[str],
    ) -> list[dict[str, Any]]:
        """向网易云拉取少量候选，仅保留最多 2 条未重复的非翻唱原版放到列表最前。"""
        try:
            ne_songs = fast_search_netease(keyword, count=5, timeout=3.0)
        except Exception:
            return []
        existing_pairs = {
            (str(i.get("name") or "").strip().lower(), str(i.get("singers") or "").strip().lower())
            for i in existing_items
        }
        added: list[dict[str, Any]] = []
        for song in ne_songs:
            try:
                item = song_to_item(song)
            except Exception:
                continue
            if item["id"] in seen_ids or not item["ext"] or not is_playable_ext(item["ext"]):
                continue
            name = str(item.get("name") or "")
            singers = str(item.get("singers") or "")
            if _is_unwanted_variant(keyword, name, singers):
                continue
            pair = (name.strip().lower(), singers.strip().lower())
            if pair in existing_pairs:
                continue
            seen_ids.add(item["id"])
            existing_pairs.add(pair)
            self._remember(song)
            added.append(item)
            if len(added) >= 2:
                break
        return added

    # ---------------------------------------------------------------- 歌手页
    def artist(self, name: str, sources: list[str] | None = None, limit: int = 50) -> dict[str, Any]:
        """搜歌手名，只留下歌手字段里真的包含这个名字的。

        音源只有关键词搜索、没有"歌手全部作品"这种接口，所以这是能做到的最好结果：
        同一个人名多抓一些（默认按 2 倍 + 至少 60 条）再过滤。
        过滤后一首都没有（比如搜出来全是翻唱）时，退回不过滤的结果。
        """
        name = (name or "").strip()
        if not name:
            return {"name": name, "total": 0, "items": [], "filtered": False}
        # 抓取量夹在「2 倍且至少 60」和 search_max 之间：
        # 想要的条数比音源实际给的多时，缓存永远凑不够 need，歌手页就会每次都真联网
        # （以前就是这样：每进一次歌手页就等 5~20 秒）。allow_short 让它先给、后台补。
        fetch = min(max(limit * 2, 60), max(SETTINGS.search_max, limit))
        items = self.search(name, sources=sources, limit=fetch, allow_short=True)
        tokens = split_artists(name)
        matched = [item for item in items if any(token in str(item.get("singers") or "").lower() for token in tokens)]
        filtered = bool(matched)
        result = matched if filtered else items
        return {"name": name, "total": len(result[:limit]), "items": result[:limit], "filtered": filtered}

    def history(self, limit: int = 20) -> list[dict[str, Any]]:
        return self.storage.recent_searches(limit)
