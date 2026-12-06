"""老格式歌曲 ID（Source:identifier）→ 哈希 ID（t + 20 hex）全链路折算与迁移测试。"""

from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from conftest import make_storage
from tonicuisc_server.cli import commands as cli_commands
from tonicuisc_server.core.song_ids import public_song_id
from tonicuisc_server.services.discover import DiscoverService
from tonicuisc_server.services.downloads import migrate_legacy_files
from tonicuisc_server.storage.lyrics import LYRIC_CACHE_VERSION


@pytest.fixture()
def storage(redis_client):
    store = make_storage(client=redis_client)
    try:
        yield store
    finally:
        store.close()


def _seed_raw_legacy_song(storage, legacy_id: str = "KuwoMusicClient:3536269", name: str = "晴天") -> None:
    """模拟切哈希之前就已经躺在 Redis 里的老歌曲记录（没有写过 songid 反向索引）。"""
    source, _, ident = legacy_id.partition(":")
    payload = json.dumps({"source": source, "identifier": ident, "song_name": name, "download_url": "http://cdn/1.mp3"})
    storage.client.hset(
        storage.key("song", legacy_id),
        mapping={
            "id": legacy_id,
            "source": source,
            "source_label": "酷我",
            "name": name,
            "singers": "周杰伦",
            "ext": "flac",
            "has_lyric": "1",
            "payload": payload,
            "url_expire_at": "9999999999.0",
            "first_seen": "100.0",
            "last_seen": "200.0",
        },
    )
    storage.client.zadd(storage.key("songs"), {legacy_id: 200.0})


def test_migrate_backfills_song_index_and_enables_hash_lookup(storage) -> None:
    legacy = "KuwoMusicClient:3536269"
    hashed = public_song_id("KuwoMusicClient", "3536269")
    _seed_raw_legacy_song(storage, legacy)

    # 迁移前没有反向索引，拿哈希 id 查不到存量老歌
    assert not storage.known_song(hashed)

    report = storage.migrate_song_ids()
    assert report["index"] == 1
    assert report["errors"] == []

    # 迁移后新老 id 都能落回同一条记录，最近入库列表也统一吐哈希 id
    assert storage.known_song(hashed)
    assert storage.known_song(legacy)
    assert storage.load_song(hashed)["song_name"] == "晴天"
    assert storage.song_meta(hashed)["id"] == hashed
    assert storage.recent_song_ids(5) == [hashed]


def test_migrate_merges_library_listening_playlists_searches_and_lyrics(storage) -> None:
    legacy = "KuwoMusicClient:102436"
    hashed = public_song_id("KuwoMusicClient", "102436")
    _seed_raw_legacy_song(storage, legacy, "夜曲")

    # 1. 历史与红心：模拟同一首歌既有老 id 记录、又有新哈希记录
    lib_hist = storage.key("lib", "u1", "history")
    meta_hist = storage.key("libmeta", "u1", "history")
    storage.client.zadd(lib_hist, {legacy: 100.0, hashed: 250.0})
    storage.client.hset(meta_hist, legacy, json.dumps({"created_at": 90.0, "play_count": 3}))
    storage.client.hset(meta_hist, hashed, json.dumps({"created_at": 200.0, "play_count": 2}))

    lib_like = storage.key("lib", "u1", "like")
    meta_like = storage.key("libmeta", "u1", "like")
    storage.client.zadd(lib_like, {legacy: 120.0})
    storage.client.hset(meta_like, legacy, json.dumps({"created_at": 120.0, "play_count": 1}))

    # 2. 听歌榜单：老 id 和新 id 各记了一半时长
    storage.client.zadd(storage.key("listen", "hot"), {legacy: 180, hashed: 60})
    storage.client.zadd(storage.key("listen", "plays"), {legacy: 2, hashed: 1})
    storage.client.zadd(storage.key("listen", "user", "u1", "songs"), {legacy: 180, hashed: 60})

    # 3. 歌单：快照里存的是老 id，再塞一条同首歌的新 id 测试去重
    pid = storage.create_playlist("u1", "常听")["id"]
    items_key = storage.key("pl", pid, "items")
    index_key = storage.key("pl", pid, "index")
    storage.client.rpush(
        items_key,
        json.dumps({"id": legacy, "at": 1.0, "song": {"id": legacy, "name": "夜曲"}}),
        json.dumps({"id": hashed, "at": 2.0, "song": {"id": hashed, "name": "夜曲"}}),
    )
    storage.client.hset(index_key, mapping={legacy: "1", hashed: "1"})

    # 4. 搜索历史 + 搜索结果缓存 + 歌词缓存
    storage.client.rpush(storage.key("search", 1) + ":songs", legacy)
    sc_key = storage.key("sc", "demo")
    storage.client.set(sc_key, json.dumps([{"id": legacy, "name": "夜曲"}]), ex=600)
    old_lyric_key = storage.key("lyric", f"v{LYRIC_CACHE_VERSION}", legacy)
    storage.client.set(old_lyric_key, json.dumps({"format": "enhanced", "ready": True, "lines": []}), ex=600)

    report = storage.migrate_song_ids()
    assert report["errors"] == []
    assert report["library"] == 2
    assert report["listening"] == 3
    assert report["playlists"] == 1
    assert report["searches"] == 2
    assert report["lyrics"] == 1

    # 验证列表合并：play_count 累加为 5，created_at 保留最早的 90.0，红心与历史都是哈希 id
    counts, likes, _ = storage.library_bundle("u1")
    assert counts["like"] == 1 and counts["history"] == 1
    assert likes == [hashed]
    hist_items = storage.library_items("u1", "history")
    assert len(hist_items) == 1
    assert hist_items[0]["id"] == hashed
    assert hist_items[0]["play_count"] == 5
    assert hist_items[0]["created_at"] == 90.0

    # 验证榜单合并：老 id 消失，时长合并成 240s / 3 次
    assert storage.hot_song_ids(10) == [hashed]
    rec = DiscoverService(storage).recommend(limit=5)
    assert len(rec["items"]) == 1
    assert rec["items"][0]["id"] == hashed
    assert rec["items"][0]["listen_seconds"] == 240
    assert rec["items"][0]["play_count"] == 3

    # 验证歌单去重与哈希化
    pl = storage.get_playlist(pid, viewer_id="u1", with_items=True)
    assert pl["count"] == 1
    assert pl["items"][0]["id"] == hashed
    assert storage.remove_playlist_item("u1", pid, hashed) is True

    # 验证搜索缓存保留 TTL 且 id 已换，歌词缓存可按哈希读出
    assert storage.client.ttl(sc_key) > 0
    assert json.loads(storage.client.get(sc_key))[0]["id"] == hashed
    assert storage.load_lyrics(hashed) is not None

    # 幂等：再跑一遍全部为 0
    again = storage.migrate_song_ids()
    assert sum(int(v) for k, v in again.items() if k != "errors") == 0


def test_unmigrated_entries_still_behave_cleanly_at_runtime(storage) -> None:
    """即使还没跑迁移，新哈希请求去删老红心、往老歌单判重也必须生效。"""
    legacy = "KuwoMusicClient:99"
    hashed = public_song_id("KuwoMusicClient", "99")
    storage.upsert_song({"id": legacy, "source": "KuwoMusicClient", "name": "枫"}, SimpleNamespace(identifier="99"))

    # 手工塞一条未迁移的老红心，用新哈希 id 取消红心应当成功删掉
    storage.client.zadd(storage.key("lib", "u1", "like"), {legacy: 10.0})
    storage.client.hset(storage.key("libmeta", "u1", "like"), legacy, json.dumps({"created_at": 10.0, "play_count": 1}))
    _, likes, _ = storage.library_bundle("u1")
    assert likes == [hashed]
    assert storage.remove_from_library("u1", "like", hashed) is True
    assert storage.library_counts("u1")["like"] == 0


def test_migrate_legacy_cache_files_and_cli_command(storage, tmp_path: Path, capsys) -> None:
    files_dir = tmp_path / "files"
    files_dir.mkdir()
    _seed_raw_legacy_song(storage, "KuwoMusicClient:1035026", "稻香")

    (files_dir / "KuwoMusicClient_1035026.flac").write_bytes(b"audio-bytes")
    (files_dir / "KuwoMusicClient_1035026.lrc").write_text("[00:00.00]词", encoding="utf-8")
    # 即使歌曲表里已经裁掉了，*MusicClient_<id> 命名也能兜底改名
    (files_dir / "KuwoMusicClient_201182467.mp3").write_bytes(b"orphan-audio")
    # 目标文件已经在时，重复老文件直接清掉但保留目标内容
    dup_hash = public_song_id("KuwoMusicClient", "888")
    (files_dir / f"{dup_hash}.flac").write_bytes(b"new-target")
    (files_dir / "KuwoMusicClient_888.flac").write_bytes(b"old-dup")

    code = cli_commands.migrate_ids_command(storage, files_dir=files_dir)
    assert code == 0
    out = capsys.readouterr().out
    assert "本地音频/歌词文件：4 个" in out

    h1 = public_song_id("KuwoMusicClient", "1035026")
    h2 = public_song_id("KuwoMusicClient", "201182467")
    assert (files_dir / f"{h1}.flac").read_bytes() == b"audio-bytes"
    assert (files_dir / f"{h1}.lrc").exists()
    assert (files_dir / f"{h2}.mp3").read_bytes() == b"orphan-audio"
    assert (files_dir / f"{dup_hash}.flac").read_bytes() == b"new-target"
    assert not any(p.name.startswith("KuwoMusicClient_") for p in files_dir.iterdir())
    assert migrate_legacy_files(files_dir, storage.song_storage_ids()) == 0
