"""推荐 + 听歌统计。

推荐的规则（按需求定的，别自己加戏）：

1. **全局**，不按用户画像：取所有人**听得最多**的歌（按累计秒数）。
2. **每次刷新都不一样**：从榜单池里随机打散再取前 N，而不是固定返回前 N。
   池子 = ``max(limit * 6, 120)``，太小的话"每天刷新"就没变化了。
3. **冷启动**：还没人听过时，退回"最近入库的歌"，不让客户端看到空列表。

为什么不在客户端做：音源和缓存都在服务端，客户端算推荐等于每台设备各搜一遍，
同一账号在 PC 和手机上看到的还不一样。
"""

from __future__ import annotations

import random
import time
from typing import Any

from ..core.song_ids import resolve_song_id
from ..storage import Storage
from .song_item import meta_to_item

#: 推荐池的下限（太小 = 每次刷新都是同一批）
MIN_POOL = 120


class DiscoverService:
    def __init__(self, storage: Storage) -> None:
        self.storage = storage

    # ---------------------------------------------------------------- 内部
    def _items(self, song_ids: list[str], *, with_stats: bool = False) -> list[dict[str, Any]]:
        """id 列表 → 接口 item（缺元信息的跳过，不让半条数据流到客户端）。

        元信息用**原始 id** 查（老 id / 哈希 id 存储层都认），对外和统计一律用哈希 id。
        """
        metas = self.storage.songs_meta(song_ids)
        canonical = {song_id: resolve_song_id(song_id) for song_id in song_ids}
        stat_keys = list(dict.fromkeys([*canonical.values(), *song_ids]))
        seconds = self.storage.listen_seconds_of(stat_keys) if with_stats else {}
        plays = self.storage.play_counts_of(stat_keys) if with_stats else {}
        items: list[dict[str, Any]] = []
        seen: set[str] = set()
        for song_id in song_ids:
            meta = metas.get(song_id)
            public = canonical[song_id]
            if not meta or public in seen:
                continue
            seen.add(public)
            item = meta_to_item(public, meta, qq_cover=meta.get("qq_cover"))
            if with_stats:
                sec = seconds.get(public, 0) + (seconds.get(song_id, 0) if song_id != public else 0)
                cnt = plays.get(public, 0) + (plays.get(song_id, 0) if song_id != public else 0)
                item["listen_seconds"] = sec
                item["play_count"] = cnt
            items.append(item)
        return items

    # ---------------------------------------------------------------- 推荐
    def recommend(self, limit: int = 30, seed: int | None = None) -> dict[str, Any]:
        pool_size = max(limit * 6, MIN_POOL)
        ids = self.storage.hot_song_ids(pool_size)
        source = "hot"
        if not ids:
            # 冷启动：没人听过（或刚清过 Redis），退回最近入库的歌
            ids = self.storage.recent_song_ids(pool_size)
            source = "recent"

        rng = random.Random(seed if seed is not None else time.time_ns())
        rng.shuffle(ids)
        picked = ids[: max(limit, 1)]
        return {
            "items": self._items(picked, with_stats=True),
            "source": source,
            "pool": len(ids),
        }

    # ---------------------------------------------------------------- 私人推荐
    def personal(
        self,
        user_id: str,
        *,
        frequent_limit: int = 12,
        daily_limit: int = 24,
        date_key: str | None = None,
    ) -> dict[str, Any]:
        """私人「最近常听 + 每日漫游」。

        - ``frequent``：按个人累计听歌时长排名的常听单曲（新号无时长时回退最近播放历史）；
        - ``daily``：按 ``user_id + 当天日期`` 固定种子的 24 首每日漫游，混合我喜欢 / 常听 / 热门池，
          同一天打开结果稳定、次日自动换新。
        """
        day = date_key or time.strftime("%Y-%m-%d", time.localtime())

        top_rows = self.storage.user_top_songs(user_id, max(frequent_limit, 30))
        top_ids = [resolve_song_id(song_id) for song_id, _ in top_rows]
        top_seconds = {resolve_song_id(song_id): sec for song_id, sec in top_rows}

        history_ids = self.storage.library_ids(user_id, "history", limit=60)
        like_ids = self.storage.library_ids(user_id, "like", limit=200)

        freq_ids: list[str] = []
        seen_freq: set[str] = set()
        for sid in [*top_ids, *history_ids]:
            if sid and sid not in seen_freq:
                seen_freq.add(sid)
                freq_ids.append(sid)
            if len(freq_ids) >= max(frequent_limit, 1):
                break

        frequent_items = self._items(freq_ids, with_stats=True)
        for item in frequent_items:
            if item["id"] in top_seconds:
                item["listen_seconds"] = top_seconds[item["id"]]

        # 每日漫游：~45% 个人常听与喜欢 + ~55% 曲库热门/新入库，按「用户 + 当天日期」固定打散
        rng = random.Random(f"daily:{user_id}:{day}")
        personal_pool = list(dict.fromkeys([*like_ids, *top_ids, *history_ids]))
        discovery_pool = list(
            dict.fromkeys([*self.storage.hot_song_ids(MIN_POOL), *self.storage.recent_song_ids(MIN_POOL)])
        )

        rng.shuffle(personal_pool)
        rng.shuffle(discovery_pool)

        personal_quota = min(len(personal_pool), max(daily_limit // 2, 1))
        picked_daily: list[str] = []
        seen_daily: set[str] = set()
        for sid in personal_pool[:personal_quota]:
            if sid not in seen_daily:
                seen_daily.add(sid)
                picked_daily.append(sid)
        for sid in discovery_pool:
            if len(picked_daily) >= max(daily_limit, 1):
                break
            cid = resolve_song_id(sid)
            if cid not in seen_daily:
                seen_daily.add(cid)
                picked_daily.append(cid)
        for sid in personal_pool[personal_quota:]:
            if len(picked_daily) >= max(daily_limit, 1):
                break
            if sid not in seen_daily:
                seen_daily.add(sid)
                picked_daily.append(sid)

        rng.shuffle(picked_daily)
        return {
            "date": day,
            "frequent": frequent_items,
            "daily": self._items(picked_daily, with_stats=True),
        }

    # ---------------------------------------------------------------- 统计
    def heatmap(self, user_id: str, days: int = 365) -> dict[str, Any]:
        """GitHub 那种格子：每天一格，值 = 当天听歌秒数。"""
        daily = self.storage.user_heatmap(user_id, days)
        return {
            "days": days,
            "total_seconds": sum(daily.values()),
            "peak_seconds": max(daily.values(), default=0),
            "streak_days": self._streak(daily),
            "items": [{"date": day, "seconds": seconds} for day, seconds in daily.items()],
        }

    def stats(self, user_id: str, top: int = 5) -> dict[str, Any]:
        """个人听歌概览：总时长、听过多少天、最常听的几首。"""
        top_rows = self.storage.user_top_songs(user_id, top)
        items = {item["id"]: item for item in self._items([song_id for song_id, _ in top_rows])}
        top_items: list[dict[str, Any]] = []
        for song_id, seconds in top_rows:
            item = items.get(resolve_song_id(song_id))
            if item is None:
                continue
            item["listen_seconds"] = seconds
            top_items.append(item)
        return {
            "total_seconds": self.storage.user_listen_total(user_id),
            "days_listened": len(self.storage.user_heatmap(user_id)),
            "top": top_items,
        }

    @staticmethod
    def _streak(daily: dict[str, int]) -> int:
        """连续听了多少天（今天还没听就从昨天往前数，否则清早打开永远是 0）。"""
        cursor = time.time()
        if time.strftime("%Y%m%d", time.localtime(cursor)) not in daily:
            cursor -= 86400
        streak = 0
        while True:
            key = time.strftime("%Y%m%d", time.localtime(cursor))
            if daily.get(key, 0) <= 0:
                break
            streak += 1
            cursor -= 86400
        return streak
