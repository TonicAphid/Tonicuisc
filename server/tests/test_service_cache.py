"""缓存策略测试：不联网、不需要 musicdl。"""

from __future__ import annotations

import dataclasses
import os
import shutil
import time
import uuid
from pathlib import Path
from types import SimpleNamespace

import pytest

from conftest import make_storage
from tonicuisc_server.services import SEARCH_RESIDUE_MAX_AGE, DownloadFailed, MusicService


@pytest.fixture()
def service() -> MusicService:
    """用项目内的临时目录，避免依赖系统 %TEMP%（CI 与本机都稳定）。"""
    root = Path(__file__).resolve().parent / "_scratch" / uuid.uuid4().hex
    root.mkdir(parents=True, exist_ok=True)
    svc = MusicService()
    svc.work_dir = root / "music"
    svc.files_dir = root / "files"
    svc.work_dir.mkdir(parents=True, exist_ok=True)
    svc.files_dir.mkdir(parents=True, exist_ok=True)
    svc.storage.close()
    svc.storage = make_storage()
    try:
        yield svc
    finally:
        svc.storage.close()
        shutil.rmtree(root, ignore_errors=True)


def test_cache_path_uses_public_hash(service: MusicService) -> None:
    """缓存文件名跟对外 id 走，不再暴露 musicdl 的音源内部编号。"""
    from tonicuisc_server.core.song_ids import public_song_id

    song = SimpleNamespace(source="KuwoMusicClient", identifier="201182467", ext=".flac")
    assert service.cache_path(song).name == public_song_id("KuwoMusicClient", "201182467") + ".flac"


def test_cached_file_migrates_legacy_name(service: MusicService) -> None:
    """哈希改造前的老文件要能被读到，并顺手搬到新名字。"""
    from tonicuisc_server.core.song_ids import public_song_id

    song = SimpleNamespace(
        source="KuwoMusicClient", identifier="201182467", ext=".flac", save_path=""
    )
    service._songs["KuwoMusicClient:201182467"] = (song, time.time() + 60)
    old = service._legacy_cache_path(song)
    old.write_bytes(b"audio")
    old.with_suffix(".lrc").write_text("[00:00.00] hi", encoding="utf-8")

    found = service.cached_file("KuwoMusicClient:201182467")

    new = service.files_dir / (public_song_id("KuwoMusicClient", "201182467") + ".flac")
    assert found == new
    assert new.read_bytes() == b"audio"
    assert new.with_suffix(".lrc").exists()
    assert not old.exists()


def test_promote_moves_file_and_cleans_run_dir(service: MusicService) -> None:
    run_dir = service.work_dir / "KuwoMusicClient" / "2026-01-01-00-00-00 天地龙鳞"
    run_dir.mkdir(parents=True)
    audio = run_dir / "天地龙鳞 - 201182467.flac"
    audio.write_bytes(b"x" * 10)
    (run_dir / "search_results.pkl").write_bytes(b"p")
    (run_dir / "天地龙鳞 - 201182467.lrc").write_text("[00:00.00] hi", encoding="utf-8")

    target = service._promote(audio, service.files_dir / "KuwoMusicClient_201182467.flac")

    assert target.exists() and target.stat().st_size == 10
    assert target.with_suffix(".lrc").exists()
    assert not run_dir.exists(), "时间戳目录应被清理"


def test_prune_keeps_audio_of_other_songs(service: MusicService) -> None:
    """同一时间戳目录里还有别的歌在下载时，不能删掉它的音频。"""
    run_dir = service.work_dir / "KuwoMusicClient" / "run"
    run_dir.mkdir(parents=True)
    (run_dir / "search_results.pkl").write_bytes(b"p")
    other = run_dir / "another-song.flac"
    other.write_bytes(b"a")

    service._prune(run_dir)

    assert other.exists() and other.stat().st_size == 1
    assert not (run_dir / "search_results.pkl").exists()
    assert run_dir.exists()


def test_prune_search_dirs_keeps_recent_and_audio(service: MusicService) -> None:
    stale = time.time() - SEARCH_RESIDUE_MAX_AGE - 10

    old = service.work_dir / "MiguMusicClient" / "old"
    old.mkdir(parents=True)
    (old / "search_results.pkl").write_bytes(b"p")
    os.utime(old, (stale, stale))

    fresh = service.work_dir / "MiguMusicClient" / "fresh"
    fresh.mkdir()
    (fresh / "search_results.pkl").write_bytes(b"p")

    keep = service.work_dir / "KuwoMusicClient" / "withaudio"
    keep.mkdir(parents=True)
    (keep / "song.flac").write_bytes(b"a")
    os.utime(keep, (stale, stale))

    service._prune_search_dirs()

    assert not old.exists(), "只有 pkl 的旧目录应删除"
    assert fresh.exists(), "刚创建的目录不能删（可能正在下载）"
    assert keep.exists(), "含音频的目录不能删"


class _FakeResponse:
    """只实现 relay() 用到的那几个接口。"""

    def __init__(self, chunks: list[bytes], headers: dict[str, str] | None = None) -> None:
        self._chunks = chunks
        self.headers = headers or {}
        self.closed = False

    def iter_content(self, chunk_size: int = 0):
        yield from self._chunks

    def close(self) -> None:
        self.closed = True


def test_relay_writes_cache_file(service: MusicService) -> None:
    target = service.files_dir / "MiguMusicClient_1.mp3"
    temp = target.with_name(target.name + ".part")
    response = _FakeResponse([b"a" * 10, b"b" * 10], {"Content-Length": "20"})

    data = b"".join(service.relay(response, target, temp))

    assert data == b"a" * 10 + b"b" * 10
    assert target.read_bytes() == data
    assert not temp.exists(), "完成后不应残留 .part"
    assert response.closed


def test_relay_drops_partial_file_on_abort(service: MusicService) -> None:
    target = service.files_dir / "MiguMusicClient_2.mp3"
    temp = target.with_name(target.name + ".part")
    response = _FakeResponse([b"a" * 10, b"b" * 10], {"Content-Length": "20"})

    generator = service.relay(response, target, temp)
    next(generator)
    generator.close()

    assert not target.exists(), "中途断开不能留下半截缓存"
    assert not temp.exists()
    assert response.closed


def test_relay_rejects_short_download(service: MusicService) -> None:
    target = service.files_dir / "MiguMusicClient_3.mp3"
    temp = target.with_name(target.name + ".part")
    response = _FakeResponse([b"a" * 10], {"Content-Length": "20"})

    b"".join(service.relay(response, target, temp))

    assert not target.exists() and not temp.exists()


def test_relay_without_content_length_does_not_cache(service: MusicService) -> None:
    """上游没给 Content-Length（chunked）时只转发不缓存。

    这种响应没法判断是不是被提前掐断；半截文件一旦进了缓存，以后就一直被当成
    整首播（时长错、开头爆音、拖到最后直接没声），比不缓存糟糕得多。
    """
    target = service.files_dir / "MiguMusicClient_4.mp3"
    temp = target.with_name(target.name + ".part")
    response = _FakeResponse([b"a" * 10, b"b" * 10], {})  # 没有 Content-Length

    data = b"".join(service.relay(response, target, temp))

    assert data == b"a" * 10 + b"b" * 10, "字节还是要照常发给播放器"
    assert not target.exists(), "长度未知就不进缓存"
    assert not temp.exists()
    assert response.closed


def test_prune_files_evicts_oldest_over_limit(service: MusicService) -> None:
    """缓存目录超过容量上限时按「最久没用」淘汰（以前完全没有上限）。"""
    import os

    paths = []
    for index, age in enumerate((100, 50, 10)):
        path = service.files_dir / f"old{index}.mp3"
        path.write_bytes(b"x" * 10)
        stamp = time.time() - age
        os.utime(path, (stamp, stamp))
        paths.append(path)

    removed = service.prune_files(max_bytes=15)  # 30 字节 → 要删到 ≤15

    assert removed == 2, "删到不超上限为止"
    assert not paths[0].exists(), "最久没用的先删"
    assert not paths[1].exists()
    assert paths[2].exists(), "最近用过的留着"
    assert sum(p.stat().st_size for p in service.files_dir.iterdir()) <= 15


def test_prune_files_keeps_everything_under_limit(service: MusicService) -> None:
    (service.files_dir / "keep.mp3").write_bytes(b"x" * 10)

    assert service.prune_files(max_bytes=1024) == 0
    assert (service.files_dir / "keep.mp3").exists()
    assert service.prune_files(max_bytes=0) == 0, "0 = 不限制"


def test_cache_played_async_is_off_by_default_and_yields_to_relay(service, monkeypatch) -> None:
    """后台补缓存默认关；打开后也不能抢正在中转的流。"""
    from tonicuisc_server.services import downloads as downloads_module

    calls: list[str] = []
    monkeypatch.setattr(service, "ensure_file", calls.append)

    monkeypatch.setattr(
        downloads_module, "SETTINGS", dataclasses.replace(downloads_module.SETTINGS, cache_played=False)
    )
    service.cache_played_async("x")
    assert calls == [] and service._cache_playback_pool is None

    monkeypatch.setattr(
        downloads_module, "SETTINGS", dataclasses.replace(downloads_module.SETTINGS, cache_played=True)
    )
    service.cache_played_async("x")
    deadline = time.time() + 2
    while not calls and time.time() < deadline:
        time.sleep(0.01)
    assert calls == ["x"]

    service._enter_relay()
    try:
        service.cache_played_async("y")
        time.sleep(0.05)
        assert calls == ["x"], "有正在中转的流时不补缓存"
    finally:
        service._exit_relay()
    service.close_cache_playback_pool()


def test_cached_file_returns_none_when_missing(service: MusicService) -> None:
    song = SimpleNamespace(
        source="MiguMusicClient",
        identifier="404",
        ext=".mp3",
        save_path=str(service.work_dir / "nothing-here.mp3"),
    )
    service._songs["MiguMusicClient:404"] = (song, time.time() + 60)
    assert service.cached_file("MiguMusicClient:404") is None

def _song(name: str, url: str, *, identifier: str = "1") -> SimpleNamespace:
    return SimpleNamespace(
        source="KuwoMusicClient",
        identifier=identifier,
        song_name=name,
        singers="歌手",
        root_source="KuwoMusicClient",
        album="专辑",
        ext="mp3",
        file_size="1 MB",
        duration="00:03:00",
        duration_s=180,
        cover_url="",
        lyric=None,
        download_url=url,
        default_download_headers={"user-agent": "test"},
        default_download_cookies=None,
    )


def test_direct_url_returns_link_when_alive(service: MusicService) -> None:
    song = _song("活着的歌", "https://cdn.example.com/a.mp3")
    service.get_song = lambda item_id: song
    service.url_alive = lambda target, url, **kwargs: None

    result = service.direct_url("KuwoMusicClient:1")

    assert result["url"] == "https://cdn.example.com/a.mp3"
    assert result["headers"] == {"user-agent": "test"}


def test_direct_url_without_check_skips_probe(service: MusicService) -> None:
    """``check=False``（给 /api/stream 的 302 用）只取链接，不探测。

    服务器探不动 ≠ 用户浏览器连不上（CDN 常按 IP 拦机器）；而且探一次最多 6 秒。
    """
    song = _song("探不动的歌", "https://cdn.example.com/a.mp3")
    service.get_song = lambda item_id: song

    def explode(*_args, **_kwargs):
        raise AssertionError("check=False 不该探测直链")

    service.url_alive = explode

    result = service.direct_url("KuwoMusicClient:1", check=False)
    assert result["url"] == "https://cdn.example.com/a.mp3"


def test_direct_url_refreshes_when_cached_link_is_stale(service: MusicService) -> None:
    stale = _song("过期的歌", "https://cdn.example.com/old.mp3")
    fresh = _song("过期的歌", "https://cdn.example.com/new.mp3")
    service.get_song = lambda item_id: stale
    service._refresh = lambda song: fresh
    service.url_alive = lambda target, url, **kwargs: None if url.endswith("new.mp3") else "HTTP 403"

    assert service.direct_url("KuwoMusicClient:1")["url"].endswith("new.mp3")


def test_direct_url_gives_up_when_refresh_does_not_help(service: MusicService) -> None:
    stale = _song("还是过期的歌", "https://cdn.example.com/old.mp3")
    service.get_song = lambda item_id: stale
    service._refresh = lambda song: stale
    service.url_alive = lambda target, url, **kwargs: "HTTP 403"

    with pytest.raises(DownloadFailed):
        service.direct_url("KuwoMusicClient:1")


def test_is_url_stale_only_says_so_when_known(service: MusicService) -> None:
    """直链过期判断：有记录且到点才叫过期；没记录 = 不知道（照旧 302）。"""
    song = _song("还记得的歌", "https://cdn.example.com/a.mp3")
    assert service.is_url_stale("KuwoMusicClient:1") is False, "从来没记过 → 不凭空改变主路径"

    service._remember(song)
    assert service.is_url_stale("KuwoMusicClient:1") is False
    assert service._songs, "顺便确认真的进内存了"

    service._url_fresh_until["KuwoMusicClient:1"] = time.time() - 1
    assert service.is_url_stale("KuwoMusicClient:1") is True
