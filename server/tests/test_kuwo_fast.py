"""酷我无锁极速搜索、按需单曲直链解析与启动加速回归测试（不联网）。"""

from __future__ import annotations

import shutil
import uuid
from pathlib import Path
from types import SimpleNamespace

import pytest

from conftest import make_storage
from tonicuisc_server.api.app import _migrate_on_startup
from tonicuisc_server.core.song_ids import public_song_id
from tonicuisc_server.services import MusicService
from tonicuisc_server.services import kuwo_fast


class _FakeResp:
    def __init__(self, *, json_data=None, text: str = "", content: bytes = b"") -> None:
        self._json = json_data
        self.text = text
        self.content = content

    def raise_for_status(self) -> None:
        return None

    def json(self):
        if self._json is None:
            raise ValueError("no json")
        return self._json


@pytest.fixture()
def service() -> MusicService:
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


def test_fast_search_kuwo_parses_abslist_without_resolving_urls(monkeypatch) -> None:
    payload = {
        "abslist": [
            {
                "MUSICRID": "MUSIC_3536269",
                "SONGNAME": "晴天&nbsp;Live",
                "ARTIST": "周杰伦",
                "ALBUM": "叶惠美",
                "DURATION": "269",
                "FORMATS": "WMA96|MP3128|MP3192|MP3H|2000kflac",
                "web_albumpic_short": "120/12/34/56.jpg",
            },
            {
                "MUSICRID": "MUSIC_10086",
                "SONGNAME": "普通歌",
                "ARTIST": "歌手B",
                "ALBUM": "专辑B",
                "DURATION": "180",
                "FORMATS": "MP3128|MP3320",
                "hts_MVPIC": "https://img.example.com/b.jpg",
            },
        ]
    }
    calls: list[str] = []
    monkeypatch.setattr(kuwo_fast._SESSION, "get", lambda url, **kw: (calls.append(url), _FakeResp(json_data=payload))[1])

    songs = kuwo_fast.fast_search_kuwo("晴天", count=30)
    assert len(calls) == 1, "整页搜索只需要 1 次 HTTP 请求"
    assert len(songs) == 2

    first, second = songs
    assert first.identifier == "3536269"
    assert first.song_name == "晴天 Live"
    assert first.ext == "flac"
    assert first.duration == "00:04:29"
    assert first.download_url == "", "搜索阶段不预解析直链"
    assert first.cover_url == "https://img2.kuwo.cn/star/albumcover/120/12/34/56.jpg"

    assert second.identifier == "10086"
    assert second.ext == "mp3"
    assert second.cover_url == "https://img.example.com/b.jpg"


def test_lazy_song_resolves_on_demand_for_both_check_modes(service: MusicService) -> None:
    lazy_song = SimpleNamespace(
        source="KuwoMusicClient",
        root_source="KuwoMusicClient",
        identifier="3536269",
        song_name="晴天",
        singers="周杰伦",
        album="叶惠美",
        ext="flac",
        duration="00:04:29",
        duration_s=269,
        file_size="",
        cover_url="",
        lyric=None,
        download_url="",
        default_download_headers={"User-Agent": "okhttp/3.10.0"},
        default_download_cookies={},
    )
    resolved_song = SimpleNamespace(
        **{**lazy_song.__dict__, "download_url": "https://cdn.example.com/3536269.flac", "ext": "flac"}
    )

    service._remember(lazy_song)
    item_id = public_song_id("KuwoMusicClient", "3536269")
    assert service.storage.url_expired(item_id) is True, "没拿过直链的歌 url_ttl=0"

    refreshes: list[str] = []

    def fake_refresh(song):
        refreshes.append(song.identifier)
        service._remember(resolved_song)
        return resolved_song

    service._refresh = fake_refresh
    # 即使 check=False（网页 302 路径），download_url 为空也必须现解析一次
    info = service.direct_url(item_id, check=False)
    assert info["url"] == "https://cdn.example.com/3536269.flac"
    assert refreshes == ["3536269"]
    assert service.storage.url_expired(item_id) is False


def test_startup_migration_skips_when_already_marked(service: MusicService, monkeypatch) -> None:
    service.storage.mark_song_id_migrated()
    assert service.storage.is_song_id_migrated() is True

    called: list[str] = []
    monkeypatch.setattr(service.storage, "migrate_song_ids", lambda: called.append("db") or {})
    monkeypatch.setattr(service, "migrate_cache_files", lambda: called.append("files") or 0)

    _migrate_on_startup(service)
    assert called == [], "已有完成标记时启动直接跳过全库扫描"
