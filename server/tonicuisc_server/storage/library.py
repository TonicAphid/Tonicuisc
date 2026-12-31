"""喜欢 / 收藏 / 播放历史（按账户隔离，读-改-写自己串行）。"""

from __future__ import annotations

import json
import time
from typing import Any

from ..core.config import SETTINGS
from ..core.song_ids import resolve_song_id
from .base import LIBRARY_KINDS, _integer, _json_dict, _number, _text

class LibraryMixin:
    # ---------------------------------------------------------------- library
    def add_to_library(self, user_id: str, kind: str, song_id: str) -> None:
        """喜欢/收藏是幂等的；历史会累加播放次数并刷新时间。

        读-改-写要整段上锁：并发播放同一首歌时，两边都读到旧的 ``play_count``
        会让计数少加一次。
        """
        now = time.time()
        canonical = resolve_song_id(song_id)  # 客户端队列里可能还是老 id，统一存成哈希
        legacy = self._storage_song_id(canonical)
        key = self._lib_key(user_id, kind)
        meta_key = self._lib_meta_key(user_id, kind)
        # 只锁「这个账户的这个列表」：全局一把锁的时候，A 用户写历史会挡住 B 用户点喜欢
        with self._lib_lock_for(user_id, kind):
            info = _json_dict(self.client.hget(meta_key, canonical))
            old_info = _json_dict(self.client.hget(meta_key, legacy)) if legacy != canonical else {}
            if kind == "history":
                created = _number(info.get("created_at")) or _number(old_info.get("created_at")) or now
                play_count = (_integer(info.get("play_count")) or 0) + (_integer(old_info.get("play_count")) or 0) + 1
            else:
                if info:
                    return  # 已经喜欢/收藏过了，时间不动
                if old_info:
                    # 老 id 下已经点过喜欢/收藏：顺手搬到哈希 id 下，时间保持不变
                    score = self.client.zscore(key, legacy) or now
                    pipe = self.client.pipeline(transaction=False)
                    pipe.zadd(key, {canonical: score})
                    pipe.hset(meta_key, canonical, json.dumps(old_info))
                    pipe.zrem(key, legacy)
                    pipe.hdel(meta_key, legacy)
                    pipe.execute()
                    return
                created, play_count = now, 1
            pipe = self.client.pipeline(transaction=False)
            pipe.zadd(key, {canonical: now})
            pipe.hset(meta_key, canonical, json.dumps({"created_at": created, "play_count": play_count}))
            if old_info:
                pipe.zrem(key, legacy)
                pipe.hdel(meta_key, legacy)
            pipe.execute()

    def remove_from_library(self, user_id: str, kind: str, song_id: str) -> bool:
        # 新旧两种 id（含反向索引指回的 Source:id）一起删：库里可能还留着没迁移的老条目
        canonical = resolve_song_id(song_id)
        targets = list(dict.fromkeys([song_id, canonical, self._storage_song_id(canonical)]))
        pipe = self.client.pipeline(transaction=False)
        for target in targets:
            pipe.zrem(self._lib_key(user_id, kind), target)
            pipe.hdel(self._lib_meta_key(user_id, kind), target)
        results = pipe.execute()
        return any(bool(results[index]) for index in range(0, len(results), 2))

    def clear_library(self, user_id: str, kind: str) -> int:
        key = self._lib_key(user_id, kind)
        removed = int(self.client.zcard(key))
        pipe = self.client.pipeline(transaction=False)
        pipe.delete(key)
        pipe.delete(self._lib_meta_key(user_id, kind))
        pipe.execute()
        return removed

    def reorder_library(self, user_id: str, kind: str, song_ids: list[str]) -> int:
        """按传入顺序重排喜欢 / 收藏列表（``zrevrange`` 倒序返回，分数递减分配）。

        未列出的原有曲目保持相对顺序顺延在后，绝不丢歌。
        """
        if kind == "history":
            return 0
        key = self._lib_key(user_id, kind)
        with self._lib_lock_for(user_id, kind):
            existing = list(self.client.zrevrange(key, 0, -1))
            if not existing:
                return 0
            # 将现有成员按规范 ID 归组（兼容可能残留的旧格式 ID）
            by_canonical: dict[str, list[str]] = {}
            canonical_order: list[str] = []
            for raw_id in existing:
                cid = resolve_song_id(raw_id)
                if cid not in by_canonical:
                    by_canonical[cid] = []
                    canonical_order.append(cid)
                by_canonical[cid].append(raw_id)

            final_order: list[str] = []
            placed: set[str] = set()
            for raw_id in song_ids:
                cid = resolve_song_id(raw_id)
                if cid in by_canonical and cid not in placed:
                    final_order.append(cid)
                    placed.add(cid)
            for cid in canonical_order:
                if cid not in placed:
                    final_order.append(cid)

            base_score = time.time()
            mapping: dict[str, float] = {}
            for idx, cid in enumerate(final_order):
                score = base_score - float(idx)
                for member in by_canonical[cid]:
                    mapping[member] = score
            if mapping:
                self.client.zadd(key, mapping)
            return len(final_order)

    def library_items(self, user_id: str, kind: str, limit: int = 200) -> list[dict[str, Any]]:
        entries = self.client.zrevrange(self._lib_key(user_id, kind), 0, max(limit, 1) - 1, withscores=True)
        if not entries:
            return []
        pipe = self.client.pipeline(transaction=False)
        for song_id, _ in entries:
            pipe.hgetall(self._song_key(song_id))
            pipe.hget(self._lib_meta_key(user_id, kind), song_id)
            pipe.get(self._cover_key(song_id))
        values = pipe.execute()

        items: list[dict[str, Any]] = []
        seen: set[str] = set()
        for index, (song_id, updated_at) in enumerate(entries):
            song = values[3 * index]
            if not song:
                continue  # 歌被裁掉了，条目留着但不显示
            canonical = resolve_song_id(song_id)
            if canonical in seen:
                continue  # 老 id 和新 id 指向同一首：只留最近那条
            seen.add(canonical)
            meta = _json_dict(values[3 * index + 1])
            qq_cover = values[3 * index + 2]
            cover_url = _text(song.get("cover_url"))
            if SETTINGS.qq_cover and qq_cover:
                cover_url = qq_cover
            items.append(
                {
                    "id": canonical,
                    "source": _text(song.get("source")),
                    "source_label": _text(song.get("source_label")),
                    "name": _text(song.get("name")),
                    "singers": _text(song.get("singers")),
                    "album": _text(song.get("album")),
                    "ext": _text(song.get("ext")),
                    "duration": _text(song.get("duration")),
                    "duration_s": _integer(song.get("duration_s")),
                    "file_size": _text(song.get("file_size")),
                    "cover_url": cover_url,
                    "has_lyric": _integer(song.get("has_lyric")) or 0,
                    "created_at": _number(meta.get("created_at")) or updated_at,
                    "updated_at": updated_at,
                    "play_count": _integer(meta.get("play_count")) or 1,
                }
            )
        return items

    def library_ids(self, user_id: str, kind: str, limit: int = 500) -> list[str]:
        out: list[str] = []
        seen: set[str] = set()
        for song_id in self.client.zrevrange(self._lib_key(user_id, kind), 0, max(limit, 1) - 1):
            canonical = resolve_song_id(song_id)
            if canonical in seen:
                continue
            seen.add(canonical)
            out.append(canonical)
        return out

    def library_counts(self, user_id: str) -> dict[str, int]:
        counts: dict[str, int] = {}
        for kind in LIBRARY_KINDS:
            counts[kind] = int(self.client.zcard(self._lib_key(user_id, kind)))
        return counts

    def library_bundle(self, user_id: str, limit: int = 500) -> tuple[dict[str, int], list[str], list[str]]:
        """``/api/library/summary`` 要的三样东西，一次往返取齐。

        以前是「3 次 counts + 2 次 ids」共 5 个命令、分 3 个来回；合成一个 pipeline
        后只有 1 个来回（本机 Redis 省的是 socket + 事件循环的往返）。
        """
        pipe = self.client.pipeline(transaction=False)
        for kind in LIBRARY_KINDS:
            pipe.zcard(self._lib_key(user_id, kind))
        pipe.zrevrange(self._lib_key(user_id, "like"), 0, max(limit, 1) - 1)
        pipe.zrevrange(self._lib_key(user_id, "favorite"), 0, max(limit, 1) - 1)
        values = pipe.execute()
        kinds = len(LIBRARY_KINDS)
        counts = {kind: int(values[index]) for index, kind in enumerate(LIBRARY_KINDS)}
        return counts, self._canonical_ids(values[kinds]), self._canonical_ids(values[kinds + 1])

    @staticmethod
    def _canonical_ids(song_ids: list[str]) -> list[str]:
        """折算成哈希 id 并去重（老 id 和新 id 指向同一首时只留一个）。"""
        return list(dict.fromkeys(resolve_song_id(song_id) for song_id in song_ids))
