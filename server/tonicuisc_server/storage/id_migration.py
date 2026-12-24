"""把老格式歌曲 id（``KuwoMusicClient:3536269``）一次性折算成对外哈希 id（``t`` + 20 位十六进制）。

对外 id 换成哈希之后，只有「新搜到的歌」是哈希；存量数据里还留着一大批老 id：

* ``songid`` 反向索引只在歌被**重新搜到**时才写，老歌没有它，哈希 id 就找不回歌曲记录；
* 收藏 / 喜欢 / 历史、听歌榜单、歌单快照、搜索历史、歌词缓存里存的都是老 id。

这里统一收拢。**幂等**：跑几次都一样，已经是哈希的条目不会再动；每一步独立，
某一步失败不影响其他步（失败原因记在报告的 ``errors`` 里）。
旧 id 折算到新 id 时**合并**而不是覆盖：播放次数 / 听歌秒数相加，时间取较早 / 较新的那个，
所以同一首歌老 id、新 id 两边都有记录时不会丢数据。
"""

from __future__ import annotations

import json
from typing import Any

from ..core.song_ids import legacy_parts, resolve_song_id
from .base import LIBRARY_KINDS, _integer, _json_dict, _number, _text


def _legacy(song_id: Any) -> bool:
    return legacy_parts(_text(song_id)) is not None


class IdMigrationMixin:
    # ------------------------------------------------------------------ 对外
    def song_storage_ids(self) -> list[str]:
        """歌曲表里所有歌的存储 id（``Source:identifier``）。"""
        return list(self.client.zrange(self._songs_key, 0, -1))

    @property
    def _id_migrated_key(self) -> str:
        return self._k("meta", "song_id_migrated")

    def is_song_id_migrated(self) -> bool:
        """本次库是否已经跑完过一次无错迁移（启动时用来 1ms 跳过全库扫描）。"""
        try:
            return self.client.get(self._id_migrated_key) == "1"
        except Exception:
            return False

    def mark_song_id_migrated(self) -> None:
        try:
            self.client.set(self._id_migrated_key, "1")
        except Exception:
            pass

    def migrate_song_ids(self) -> dict[str, Any]:
        """跑完整个迁移，返回每一步处理了多少条。"""
        report: dict[str, Any] = {"errors": []}
        steps = (
            ("index", self._migrate_song_index),
            ("library", self._migrate_library_ids),
            ("listening", self._migrate_listening_ids),
            ("playlists", self._migrate_playlist_ids),
            ("searches", self._migrate_search_ids),
            ("lyrics", self._migrate_lyric_keys),
        )
        for name, step in steps:
            try:
                report[name] = step()
            except Exception as exc:  # 一步失败不能连累别的步骤
                report[name] = 0
                report["errors"].append(f"{name}: {type(exc).__name__}: {exc}")
        if not report["errors"]:
            self.mark_song_id_migrated()
        return report

    # ------------------------------------------------------------------ 歌曲表
    def _migrate_song_index(self) -> int:
        """给每首老歌补上「哈希 id → 存储 id」的索引，并把记录里的 ``id`` 字段改成哈希。"""
        ids = [song_id for song_id in self.song_storage_ids() if _legacy(song_id)]
        if not ids:
            return 0
        index = self.client.hgetall(self._songid_key) or {}
        pipe = self.client.pipeline(transaction=False)
        for song_id in ids:
            pipe.hget(self._k("song", song_id), "id")
        stored_ids = pipe.execute()

        pipe = self.client.pipeline(transaction=False)
        changed = 0
        for song_id, stored in zip(ids, stored_ids):
            public = resolve_song_id(song_id)
            touched = False
            if index.get(public) != song_id:
                pipe.hset(self._songid_key, public, song_id)
                touched = True
            if stored is not None and stored != public:
                pipe.hset(self._k("song", song_id), "id", public)
                touched = True
            changed += touched
        pipe.execute()
        self._storage_id_cache.clear()
        return changed

    # ------------------------------------------------------------------ 收藏 / 喜欢 / 历史
    def _migrate_library_ids(self) -> int:
        moved = 0
        prefix = self._k("lib") + ":"
        for key in list(self.client.scan_iter(match=prefix + "*", count=200)):
            user_id, _, kind = key[len(prefix):].rpartition(":")
            if not user_id or kind not in LIBRARY_KINDS:
                continue
            with self._lib_lock_for(user_id, kind):
                entries = self.client.zrange(key, 0, -1, withscores=True)
                legacy_entries = [(song_id, score) for song_id, score in entries if _legacy(song_id)]
                if not legacy_entries:
                    continue
                meta_key = self._lib_meta_key(user_id, kind)
                for old_id, old_score in legacy_entries:
                    new_id = resolve_song_id(old_id)
                    old_meta = _json_dict(self.client.hget(meta_key, old_id))
                    new_meta = _json_dict(self.client.hget(meta_key, new_id))
                    new_score = self.client.zscore(key, new_id)

                    created_values = [
                        value
                        for value in (_number(old_meta.get("created_at")), _number(new_meta.get("created_at")))
                        if value
                    ]
                    created = min(created_values) if created_values else old_score
                    if kind == "history":
                        plays = (_integer(old_meta.get("play_count")) or 0) + (_integer(new_meta.get("play_count")) or 0)
                    else:
                        plays = 1
                    pipe = self.client.pipeline(transaction=False)
                    pipe.zadd(key, {new_id: max(old_score, new_score or 0.0)})
                    pipe.hset(meta_key, new_id, json.dumps({"created_at": created, "play_count": max(plays, 1)}))
                    pipe.zrem(key, old_id)
                    pipe.hdel(meta_key, old_id)
                    pipe.execute()
                    moved += 1
        return moved

    # ------------------------------------------------------------------ 听歌榜单
    def _merge_zset_ids(self, key: str) -> int:
        """zset 里老 id 的分数加到新 id 上，再删掉老 id。"""
        entries = [(member, score) for member, score in self.client.zrange(key, 0, -1, withscores=True) if _legacy(member)]
        if not entries:
            return 0
        pipe = self.client.pipeline(transaction=False)
        for old_id, score in entries:
            pipe.zincrby(key, score, resolve_song_id(old_id))
            pipe.zrem(key, old_id)
        pipe.execute()
        return len(entries)

    def _migrate_listening_ids(self) -> int:
        moved = self._merge_zset_ids(self._listen_hot_key()) + self._merge_zset_ids(self._listen_plays_key())
        prefix = self._k("listen", "user") + ":"
        for key in list(self.client.scan_iter(match=prefix + "*:songs", count=200)):
            moved += self._merge_zset_ids(key)
        return moved

    # ------------------------------------------------------------------ 歌单
    def _migrate_playlist_ids(self) -> int:
        """歌单里每首歌的快照 id 和「加过没」索引都换成哈希；老 id、新 id 都有的去重。"""
        changed_lists = 0
        prefix = self._k("pl") + ":"
        for key in list(self.client.scan_iter(match=prefix + "*:items", count=200)):
            playlist_id = key[len(prefix):-len(":items")]
            if not playlist_id:
                continue
            raw_entries = self.client.lrange(key, 0, -1)
            kept: list[str] = []
            ids: list[str] = []
            seen: set[str] = set()
            dirty = False
            for raw in raw_entries:
                data = _json_dict(raw)
                song_id = _text(data.get("id")) if data else ""
                if not song_id:
                    kept.append(raw)  # 看不懂的条目原样留着，别替用户删
                    continue
                canonical = resolve_song_id(song_id)
                if canonical in seen:
                    dirty = True  # 老 id 和新 id 指向同一首：只留先加的那条
                    continue
                seen.add(canonical)
                ids.append(canonical)
                if canonical != song_id:
                    data["id"] = canonical
                    song = data.get("song")
                    if isinstance(song, dict):
                        song["id"] = canonical
                    raw = json.dumps(data, ensure_ascii=False)
                    dirty = True
                kept.append(raw)
            if not dirty:
                continue
            index_key = self._pl_index_key(playlist_id)
            pipe = self.client.pipeline(transaction=False)
            pipe.delete(key)
            pipe.delete(index_key)
            if kept:
                pipe.rpush(key, *kept)
            if ids:
                pipe.hset(index_key, mapping={song_id: "1" for song_id in ids})
            pipe.execute()
            changed_lists += 1
        return changed_lists

    # ------------------------------------------------------------------ 搜索记录 / 搜索缓存
    def _migrate_search_ids(self) -> int:
        changed = 0
        prefix = self._k("search") + ":"
        for key in list(self.client.scan_iter(match=prefix + "*:songs", count=200)):
            ids = self.client.lrange(key, 0, -1)
            if not any(_legacy(song_id) for song_id in ids):
                continue
            pipe = self.client.pipeline(transaction=False)
            pipe.delete(key)
            pipe.rpush(key, *[resolve_song_id(song_id) for song_id in ids])
            pipe.execute()
            changed += 1

        # 搜索结果缓存里 item["id"] 也可能是老的（从 SQLite 导入的那批）；TTL 原样保留
        for key in list(self.client.scan_iter(match=self._k("sc") + ":*", count=200)):
            raw = self.client.get(key)
            if not raw:
                continue
            try:
                items = json.loads(raw)
            except (TypeError, ValueError):
                continue
            if not isinstance(items, list):
                continue
            dirty = False
            for item in items:
                if isinstance(item, dict) and _legacy(item.get("id")):
                    item["id"] = resolve_song_id(item["id"])
                    dirty = True
            if not dirty:
                continue
            ttl = int(self.client.ttl(key))
            if ttl == -2:
                continue
            payload = json.dumps(items, ensure_ascii=False)
            self.client.set(key, payload, ex=ttl if ttl > 0 else None)
            changed += 1
        return changed

    # ------------------------------------------------------------------ 歌词缓存
    def _migrate_lyric_keys(self) -> int:
        moved = 0
        prefix = self._k("lyric") + ":"
        for key in list(self.client.scan_iter(match=prefix + "*", count=200)):
            version, _, song_id = key[len(prefix):].partition(":")
            if not version or not _legacy(song_id):
                continue
            new_key = self._k("lyric", version, resolve_song_id(song_id))
            if self.client.exists(new_key):
                self.client.delete(key)  # 新 key 已经有了（更新鲜），老的直接丢
            else:
                self.client.rename(key, new_key)  # rename 连 TTL 一起带走
            moved += 1
        return moved
