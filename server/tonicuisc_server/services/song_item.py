"""musicdl 的 ``SongInfo`` → 接口 item。"""

from __future__ import annotations

from typing import Any

from ..core.config import source_label
from ..core.song_ids import public_song_id
from ..core.text import clean


def song_to_item(song: Any) -> dict[str, Any]:
    """把 musicdl 的 SongInfo 变成接口返回的 item。"""
    return {
        "id": public_song_id(song.source, song.identifier),
        "source": song.source,
        "source_label": source_label(str(song.source)),
        "root_source": clean(song.root_source),
        "name": clean(song.song_name, "未知歌曲"),
        "singers": clean(song.singers, "未知歌手"),
        "album": clean(song.album),
        "ext": clean(song.ext).lstrip("."),
        "duration": clean(song.duration),
        "duration_s": song.duration_s,
        "file_size": clean(song.file_size),
        "cover_url": clean(song.cover_url),
        "has_lyric": bool(clean(song.lyric)),
    }


def meta_to_item(
    item_id: str,
    meta: dict[str, Any],
    *,
    qq_cover: str | None = None,
) -> dict[str, Any]:
    """Redis 里存的歌曲元信息 → 接口 item。

    和 :func:`song_to_item` **字段必须一致**：客户端只有一套解析
    （``Song.fromJson``），多一个少一个都会在某个页面上变成空白。
    推荐、歌单、播放历史都走这里，别各写各的。
    """
    cover = clean(meta.get("cover_url"))
    if qq_cover:
        cover = qq_cover
    return {
        "id": item_id,
        "source": clean(meta.get("source")),
        "source_label": clean(meta.get("source_label")),
        "root_source": clean(meta.get("root_source")),
        "name": clean(meta.get("name"), "未知歌曲"),
        "singers": clean(meta.get("singers"), "未知歌手"),
        "album": clean(meta.get("album")),
        "ext": clean(meta.get("ext")).lstrip("."),
        "duration": clean(meta.get("duration")),
        "duration_s": int(float(meta.get("duration_s") or 0)),
        "file_size": clean(meta.get("file_size")),
        "cover_url": cover,
        "has_lyric": clean(meta.get("has_lyric")) in {"1", "True", "true"},
    }
