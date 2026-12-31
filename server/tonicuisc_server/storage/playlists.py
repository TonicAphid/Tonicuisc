"""用户歌单：自己建，可公开（别人搜得到）或私密。

数据形状（全部带 ``tonicuisc:`` 前缀）：

* ``pl:<id>``        hash —— 元信息：owner / name / description / public / created / updated
* ``pl:<id>:items``  list —— 每项一个 JSON（**含整首歌快照**，见下）
* ``pl:<id>:index``  hash —— song_id → 1，用来快速判断"加过没"（list 里按 id 找要全扫）
* ``user:<uid>:pls`` zset —— 我的歌单，按 updated 排序
* ``pl:public``      zset —— 公开歌单索引（搜索只看这份，私密歌单永远搜不到）
* ``pl:names``       hash —— id → 小写歌名（搜索过滤用；歌单数量是"用户级"规模，够用）

**为什么 item 里存整首歌的快照**：``prune_songs`` 只保护 ``lib:*`` 引用过的歌。
歌单如果只存 id，歌被裁掉之后，别人的公开歌单里就会出现空白项。存快照后歌单自洽；
真正播放时仍然走 ``/api/url/{id}``（服务端没缓存会重新搜），所以快照旧一点没关系。
"""

from __future__ import annotations

import json
import time
from typing import Any

from ..core.song_ids import resolve_song_id
from .base import _integer, _json_dict, _number, _text

#: 歌单名的长度上限（防止拿歌单名当公告栏）
MAX_NAME_LENGTH = 60
MAX_DESCRIPTION_LENGTH = 300
#: 单个歌单最多多少首
MAX_ITEMS = 1000


class PlaylistMixin:
    # ---------------------------------------------------------------- keys
    def _pl_key(self, playlist_id: str) -> str:
        return self._k("pl", playlist_id)

    def _pl_items_key(self, playlist_id: str) -> str:
        return self._k("pl", playlist_id, "items")

    def _pl_index_key(self, playlist_id: str) -> str:
        return self._k("pl", playlist_id, "index")

    def _pl_seq_key(self) -> str:
        return self._k("pl", "seq")

    def _pl_public_key(self) -> str:
        return self._k("pl", "public")

    def _pl_names_key(self) -> str:
        return self._k("pl", "names")

    def _user_playlists_key(self, user_id: str) -> str:
        return self._k("user", user_id, "pls")

    # ---------------------------------------------------------------- 内部
    def _playlist_meta(self, playlist_id: str) -> dict[str, Any] | None:
        raw = self.client.hgetall(self._pl_key(playlist_id))
        return raw or None

    def _owned_playlist(self, user_id: str, playlist_id: str) -> dict[str, Any] | None:
        meta = self._playlist_meta(playlist_id)
        if not meta or _text(meta.get("owner")) != user_id:
            return None
        return meta

    def _view(self, meta: dict[str, Any], *, viewer_id: str | None = None) -> dict[str, Any]:
        playlist_id = _text(meta.get("id"))
        return {
            "id": playlist_id,
            "name": _text(meta.get("name")),
            "description": _text(meta.get("description")),
            "public": _text(meta.get("public")) == "1",
            "cover": self._first_item_cover(playlist_id),
            "owner": _text(meta.get("owner")),
            "mine": bool(viewer_id) and _text(meta.get("owner")) == viewer_id,
            "count": int(self.client.llen(self._pl_items_key(playlist_id))),
            "created_at": _number(meta.get("created")) or 0.0,
            "updated_at": _number(meta.get("updated")) or 0.0,
        }

    def _first_item_cover(self, playlist_id: str) -> str:
        """歌单封面 = 第一首歌的封面；空歌单 / 老快照没有封面时返回空串。

        列表接口（``user_playlists`` / 公开歌单搜索）直接带上，客户端不用为了
        一张缩略图去逐首拉歌单详情。
        """
        raw = self.client.lindex(self._pl_items_key(playlist_id), 0)
        entry = _json_dict(raw)
        song = entry.get("song")
        if not isinstance(song, dict):
            return ""
        return _text(song.get("cover_url"))

    def _raw_items(self, playlist_id: str) -> list[dict[str, Any]]:
        raw = self.client.lrange(self._pl_items_key(playlist_id), 0, MAX_ITEMS - 1)
        items: list[dict[str, Any]] = []
        for entry in raw:
            data = _json_dict(entry)
            if data and data.get("id"):
                items.append(data)
        return items

    def _touch(self, playlist_id: str, *, public: bool) -> None:
        now = time.time()
        pipe = self.client.pipeline(transaction=False)
        pipe.hset(self._pl_key(playlist_id), "updated", repr(now))
        if public:
            pipe.zadd(self._pl_public_key(), {playlist_id: now})
        else:
            pipe.zrem(self._pl_public_key(), playlist_id)
        pipe.execute()

    # ---------------------------------------------------------------- 增删改
    def create_playlist(
        self,
        user_id: str,
        name: str,
        description: str = "",
        *,
        public: bool = False,
    ) -> dict[str, Any]:
        cleaned = name.strip()[:MAX_NAME_LENGTH] or "未命名歌单"
        now = time.time()
        seq = int(self.client.incr(self._pl_seq_key()))
        playlist_id = format(seq, "06x")
        pipe = self.client.pipeline(transaction=False)
        pipe.hset(
            self._pl_key(playlist_id),
            mapping={
                "id": playlist_id,
                "owner": user_id,
                "name": cleaned,
                "description": description.strip()[:MAX_DESCRIPTION_LENGTH],
                "public": "1" if public else "0",
                "created": repr(now),
                "updated": repr(now),
            },
        )
        pipe.zadd(self._user_playlists_key(user_id), {playlist_id: now})
        pipe.hset(self._pl_names_key(), playlist_id, cleaned.lower())
        pipe.execute()
        if public:
            self.client.zadd(self._pl_public_key(), {playlist_id: now})
        meta = self._playlist_meta(playlist_id) or {}
        return self._view(meta, viewer_id=user_id)

    def update_playlist(
        self,
        user_id: str,
        playlist_id: str,
        *,
        name: str | None = None,
        description: str | None = None,
        public: bool | None = None,
    ) -> dict[str, Any] | None:
        meta = self._owned_playlist(user_id, playlist_id)
        if meta is None:
            return None
        updates: dict[str, str] = {}
        if name is not None:
            cleaned = name.strip()[:MAX_NAME_LENGTH] or _text(meta.get("name"))
            updates["name"] = cleaned
            self.client.hset(self._pl_names_key(), playlist_id, cleaned.lower())
        if description is not None:
            updates["description"] = description.strip()[:MAX_DESCRIPTION_LENGTH]
        if public is not None:
            updates["public"] = "1" if public else "0"
        if updates:
            self.client.hset(self._pl_key(playlist_id), mapping=updates)
        self._touch(playlist_id, public=public if public is not None else _text(meta.get("public")) == "1")
        meta = self._playlist_meta(playlist_id) or {}
        return self._view(meta, viewer_id=user_id)

    def delete_playlist(self, user_id: str, playlist_id: str) -> bool:
        if self._owned_playlist(user_id, playlist_id) is None:
            return False
        pipe = self.client.pipeline(transaction=False)
        pipe.delete(
            self._pl_key(playlist_id),
            self._pl_items_key(playlist_id),
            self._pl_index_key(playlist_id),
        )
        pipe.zrem(self._user_playlists_key(user_id), playlist_id)
        pipe.zrem(self._pl_public_key(), playlist_id)
        pipe.hdel(self._pl_names_key(), playlist_id)
        pipe.execute()
        return True

    # ---------------------------------------------------------------- 歌曲
    def add_playlist_item(
        self,
        user_id: str,
        playlist_id: str,
        item: dict[str, Any],
    ) -> dict[str, Any] | None:
        """加一首歌。**幂等**：已经在里面就不重复加（返回当前歌单）。"""
        meta = self._owned_playlist(user_id, playlist_id)
        if meta is None:
            return None
        song_id = resolve_song_id(_text(item.get("id")))
        if not song_id:
            return None
        item = {**item, "id": song_id}  # 快照里的 id 也用哈希，和索引保持一致
        if int(self.client.llen(self._pl_items_key(playlist_id))) >= MAX_ITEMS:
            return None
        index_key = self._pl_index_key(playlist_id)
        # 老歌单的 index 里可能还挂着未迁移的 Source:id，折算后再比避免同一首加两遍
        already = any(resolve_song_id(existing) == song_id for existing in self.client.hkeys(index_key))
        if not already and self.client.hsetnx(index_key, song_id, "1"):
            self.client.rpush(
                self._pl_items_key(playlist_id),
                json.dumps({"id": song_id, "at": time.time(), "song": item}, ensure_ascii=False),
            )
            self._touch(playlist_id, public=_text(meta.get("public")) == "1")
        return self.get_playlist(playlist_id, viewer_id=user_id, with_items=True)

    def remove_playlist_item(self, user_id: str, playlist_id: str, song_id: str) -> bool:
        meta = self._owned_playlist(user_id, playlist_id)
        if meta is None:
            return False
        song_id = _text(song_id)
        canonical = resolve_song_id(song_id)
        # 新旧两种 id（含反向索引指回的 Source:id）都试：歌单里可能还留着没迁移的老条目
        removed_any = False
        for candidate in dict.fromkeys([canonical, song_id, self._storage_song_id(canonical)]):
            if int(self.client.hdel(self._pl_index_key(playlist_id), candidate) or 0):
                removed_any = True
        if not removed_any:
            return False
        kept = [
            json.dumps(entry, ensure_ascii=False)
            for entry in self._raw_items(playlist_id)
            if resolve_song_id(_text(entry.get("id"))) != canonical
        ]
        pipe = self.client.pipeline(transaction=False)
        pipe.delete(self._pl_items_key(playlist_id))
        if kept:
            pipe.rpush(self._pl_items_key(playlist_id), *kept)
        pipe.execute()
        self._touch(playlist_id, public=_text(meta.get("public")) == "1")
        return True

    # ---------------------------------------------------------------- 读取
    def get_playlist(
        self,
        playlist_id: str,
        *,
        viewer_id: str | None = None,
        with_items: bool = False,
    ) -> dict[str, Any] | None:
        """私密歌单对别人**当作不存在**（404），不泄露"这里有个私密歌单"。"""
        meta = self._playlist_meta(playlist_id)
        if meta is None:
            return None
        is_owner = bool(viewer_id) and _text(meta.get("owner")) == viewer_id
        if _text(meta.get("public")) != "1" and not is_owner:
            return None
        view = self._view(meta, viewer_id=viewer_id)
        if with_items:
            items: list[dict[str, Any]] = []
            for entry in self._raw_items(playlist_id):
                song = entry.get("song")
                if isinstance(song, dict):
                    song = {**song, "id": resolve_song_id(_text(song.get("id") or entry.get("id")))}
                    items.append(song)
            view["items"] = items
        return view

    def _views_batch(
        self,
        playlist_ids: list[str],
        *,
        viewer_id: str | None = None,
        require_public: bool = False,
    ) -> list[dict[str, Any]]:
        """一次 pipeline 批量读取歌单元信息、首曲封面和曲目数，消除列表 N+1 查询。"""
        if not playlist_ids:
            return []
        pipe = self.client.pipeline(transaction=False)
        for pid in playlist_ids:
            pipe.hgetall(self._pl_key(pid))
            pipe.lindex(self._pl_items_key(pid), 0)
            pipe.llen(self._pl_items_key(pid))
        values = pipe.execute()

        out: list[dict[str, Any]] = []
        for idx, _pid in enumerate(playlist_ids):
            meta = values[3 * idx]
            first_raw = values[3 * idx + 1]
            count = values[3 * idx + 2]
            if not meta:
                continue
            is_public = _text(meta.get("public")) == "1"
            if require_public and not is_public:
                continue
            entry = _json_dict(first_raw)
            song = entry.get("song")
            cover = _text(song.get("cover_url")) if isinstance(song, dict) else ""
            owner = _text(meta.get("owner"))
            out.append(
                {
                    "id": _text(meta.get("id")),
                    "name": _text(meta.get("name")),
                    "description": _text(meta.get("description")),
                    "public": is_public,
                    "cover": cover,
                    "owner": owner,
                    "mine": bool(viewer_id) and owner == viewer_id,
                    "count": int(count or 0),
                    "created_at": _number(meta.get("created")) or 0.0,
                    "updated_at": _number(meta.get("updated")) or 0.0,
                }
            )
        return out

    def reorder_playlist_items(
        self,
        user_id: str,
        playlist_id: str,
        song_ids: list[str],
    ) -> dict[str, Any] | None:
        """按客户端传入的歌曲 ID 顺序重排歌单；未列出的原有曲目顺延附后，绝不丢歌。"""
        meta = self._owned_playlist(user_id, playlist_id)
        if meta is None:
            return None
        existing = self._raw_items(playlist_id)
        if not existing:
            return self._view(meta, viewer_id=user_id)

        by_id: dict[str, dict[str, Any]] = {}
        order_keys: list[str] = []
        for entry in existing:
            cid = resolve_song_id(_text(entry.get("id")))
            if cid and cid not in by_id:
                by_id[cid] = entry
                order_keys.append(cid)

        reordered: list[dict[str, Any]] = []
        placed: set[str] = set()
        for raw_id in song_ids:
            cid = resolve_song_id(raw_id)
            if cid in by_id and cid not in placed:
                reordered.append(by_id[cid])
                placed.add(cid)
        for cid in order_keys:
            if cid not in placed:
                reordered.append(by_id[cid])

        items_key = self._pl_items_key(playlist_id)
        pipe = self.client.pipeline(transaction=False)
        pipe.delete(items_key)
        if reordered:
            pipe.rpush(items_key, *[json.dumps(item, ensure_ascii=False) for item in reordered])
        pipe.execute()
        self._touch(playlist_id, public=_text(meta.get("public")) == "1")
        return self._view(self._playlist_meta(playlist_id) or meta, viewer_id=user_id)

    def user_playlists(self, user_id: str) -> list[dict[str, Any]]:
        ids = list(self.client.zrevrange(self._user_playlists_key(user_id), 0, -1))
        return self._views_batch(ids, viewer_id=user_id)

    def public_playlists(self, limit: int = 50) -> list[dict[str, Any]]:
        ids = list(self.client.zrevrange(self._pl_public_key(), 0, max(limit, 1) - 1))
        return self._views_batch(ids, require_public=True)

    def search_public_playlists(self, query: str, limit: int = 20) -> list[dict[str, Any]]:
        """只在**公开**歌单里按名字搜；空查询返回最新公开歌单。"""
        # _pl_public_key() 本身就是按 updated 倒序排列的 ZSET，直接保留顺序即可，无需逐条 hgetall 排序
        public_ids = list(self.client.zrevrange(self._pl_public_key(), 0, -1))
        if not public_ids:
            return []
        needle = query.strip().lower()
        if not needle:
            return self._views_batch(public_ids[: max(limit, 1)], require_public=True)
        names = self.client.hgetall(self._pl_names_key()) or {}
        hits = [pid for pid in public_ids if needle in _text(names.get(pid)).lower()]
        return self._views_batch(hits[: max(limit, 1)], require_public=True)
