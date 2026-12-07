"""QQ 歌单导入：URL 解析 / 拉取容错 / 匹配 / 接口流程（全部假网络）。"""

from __future__ import annotations

import threading
import time
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from tonicuisc_server.api import app
from tonicuisc_server.api.routes import importer as importer_routes
from tonicuisc_server.core.song_ids import public_song_id
from tonicuisc_server.services import importer
from tonicuisc_server.services.importer import (
    ImportSourceError,
    QQPlaylist,
    QQTrack,
    match_item,
    playlist_id_from_url,
)

client = TestClient(app)


@pytest.fixture(autouse=True)
def _reset_import_jobs():
    importer_routes.reset_manager()
    yield
    importer_routes.reset_manager()


# ------------------------------------------------------------------ URL 解析
@pytest.mark.parametrize(
    ("value", "expected"),
    [
        # 用户实际分享的链接
        (
            "https://y.qq.com/n/ryqq_v2/playlist/9659393897?ADTAG=h5_share_playlist"
            "&redirecttag=mn.redirect.custom&mnst=1.28",
            "9659393897",
        ),
        ("https://y.qq.com/n/ryqq/playlist/123", "123"),
        ("https://i.y.qq.com/n2/m/share/details/taoge.html?ADTAG=x&id=456", "456"),
        ("https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?disstid=789", "789"),
        (" 9659393897 ", "9659393897"),
    ],
)
def test_playlist_id_from_url(value: str, expected: str) -> None:
    assert playlist_id_from_url(value) == expected


@pytest.mark.parametrize(
    "value",
    [
        "https://example.com/playlist/1",
        "https://y.qq.com.evil.com/playlist/1",
        "file:///etc/passwd",
        "https://y.qq.com/n/ryqq/playlist",
        "https://y.qq.com/n/ryqq/playlist/９６５９",
        "",
    ],
)
def test_playlist_id_from_url_rejects(value: str) -> None:
    with pytest.raises(ValueError):
        playlist_id_from_url(value)


# ------------------------------------------------------------------ 拉取歌单
class _Resp:
    def __init__(self, payload=None, status_code: int = 200) -> None:
        self._payload = payload
        self.status_code = status_code

    def raise_for_status(self) -> None:
        if self.status_code >= 400:
            raise RuntimeError(f"{self.status_code} Server Error")

    def json(self):
        if self._payload is None:
            raise ValueError("不是 JSON")
        return self._payload


def _payload(name: str = "好", count: int = 2) -> dict:
    songs = [
        {"songname": "晴天", "singer": [{"name": "周杰伦"}], "albumname": "叶惠美", "albummid": "m1"},
        {"songname": "不存在的歌", "singer": [{"name": "无名氏"}]},
    ][:count]
    return {"code": 0, "cdlist": [{"dissname": name, "logo": "https://cover/x.jpg", "songlist": songs}]}


def test_fetch_playlist(monkeypatch) -> None:
    monkeypatch.setattr(importer.requests, "get", lambda *args, **kwargs: _Resp(_payload()))
    playlist = importer.fetch_qq_playlist("1")
    assert playlist.name == "好"
    assert playlist.cover == "https://cover/x.jpg"
    assert [track.title for track in playlist.songs] == ["晴天", "不存在的歌"]
    assert playlist.songs[0].artists == "周杰伦"
    assert playlist.songs[0].album == "叶惠美"


def test_fetch_fails_over_when_first_host_500s(monkeypatch) -> None:
    seen: list[str] = []

    def fake_get(url: str, **kwargs) -> _Resp:
        seen.append(url)
        if "c.y.qq.com" in url:
            return _Resp(status_code=500)
        return _Resp(_payload())

    monkeypatch.setattr(importer.requests, "get", fake_get)
    assert importer.fetch_qq_playlist("1").name == "好"
    assert any("c6.y.qq.com" in url for url in seen), "第一台 500 后必须换节点"


def test_fetch_private_playlist_reports_clearly(monkeypatch) -> None:
    monkeypatch.setattr(importer.requests, "get", lambda *args, **kwargs: _Resp({"code": 0, "cdlist": []}))
    with pytest.raises(ImportSourceError, match="不存在|未公开"):
        importer.fetch_qq_playlist("1")


# -------------------------------------------------------------------- 匹配
def _item(name: str, singers: str, item_id: str = "t1") -> dict:
    return {"id": item_id, "name": name, "singers": singers}


@pytest.mark.parametrize(
    ("title", "artists", "got_name", "got_singers"),
    [
        # 下面都是真实 Kuwo 搜索结果：之前 12 首韩语歌全部没匹配上
        ("다시 너를 (再次见到你)", "Mad Clown (매드 클라운)/金娜英 (김나영)", "다시 너를 (再次见到你)", "매드 클라운 (Mad Clown)&김나영"),
        ("나만 바라봐 (只看着我)", "TAEYANG (太阳)", "나만 바라봐", "TAEYANG"),
        ("모 아니면 도 (Go Big or Go Home)", "ENHYPEN (엔하이픈)", "모 아니면 도 (Go Big or Go Home)", "ENHYPEN"),
        ("캔디 (糖果)", "H.O.T.", "캔디 (Candy)", "H.O.T"),
        ("나비소녀 (Don't Go) (蝴蝶少女) (Korean Ver.)", "EXO (엑소)", "나비소녀 (Don't Go)", "EXO"),
        ("불공평해 (Unfair) (偏心)", "EXO (엑소)", "불공평해 (Unfair)", "EXO"),
        ("나의 세상으로 (Angel) (你的世界)", "EXO-K (엑소케이)", "你的世界 (Angel)", "EXO"),
        ("첫 눈 (初雪)", "EXO (엑소)", "첫 눈 (初雪) (Live)", "EXO"),
        ("지나갈 테니 (顺其自然) (Been Through)", "EXO (엑소)", "지나갈 테니 (Been Through)", "EXO"),
        ("너를 위해 (为了你)", "CHEN (첸)/伯贤 (백현)/XIUMIN (시우민)", "너를 위해", "첸&백현&시우민"),
        ("유성우 (Lady Luck) (流星雨)", "EXO (엑소)", "유성우 (Lady Luck)", "EXO"),
        ("Way Back Home", "SHAUN (숀)", "Way Back Home (Sam Feldt Edit)", "숀&Conor Maynard"),
    ],
)
def test_korean_titles_with_translation_match(
    title: str, artists: str, got_name: str, got_singers: str
) -> None:
    """QQ 的「韩语标题 (中文翻译)」要和音源的任意一种写法对上，不能把韩文过滤成空串。"""
    assert match_item([_item(got_name, got_singers)], title, artists) is not None


def test_translation_word_does_not_match_unrelated_song() -> None:
    # 翻译词（Angel）太泛：不能因为歌名里都有 Angel 就认成同一首
    assert match_item([_item("Angel Eyes", "EXO")], "你的世界 (Angel)", "EXO") is None


def test_match_requires_singer() -> None:
    items = [_item("晴天", "五月天", "t1"), _item("晴天", "周杰伦", "t2")]
    assert match_item(items, "晴天", "周杰伦")["id"] == "t2"
    assert match_item([_item("晴天", "五月天")], "晴天", "周杰伦") is None


def test_match_accepts_title_suffix() -> None:
    assert match_item([_item("晴天 (Live)", "周杰伦")], "晴天", "周杰伦") is not None
    assert match_item([_item("晴天（伴奏）", "周杰伦")], "晴天", "周杰伦") is not None


def test_match_rejects_short_fragment() -> None:
    assert match_item([_item("XY&Z", "松本梨香")], "不存在的歌名xyzabc", "无") is None
    # 两三个字的短歌名不做「包含」匹配，否则「晴天」会认成「晴天和猫」
    assert match_item([_item("晴天和猫", "花粥")], "晴天", "花粥") is None


# ------------------------------------------------------------------ 接口流程
def _seed_song(service) -> str:
    """模拟「这首歌之前被搜到过」：元信息 + 反向索引都写进库。"""
    service.storage.upsert_song(
        {
            "id": "KuwoMusicClient:1",
            "source": "KuwoMusicClient",
            "ext": "mp3",
            "name": "晴天",
            "singers": "周杰伦",
        },
        SimpleNamespace(),
    )
    return public_song_id("KuwoMusicClient", "1")


def _wait_job(job_id: str) -> dict:
    job: dict = {}
    for _ in range(200):
        job = client.get(f"/api/import/{job_id}").json()["job"]
        if job["state"] in {"done", "failed", "cancelled"}:
            break
        time.sleep(0.02)
    return job


def test_import_creates_playlist_and_reports_unmatched(app_env, monkeypatch) -> None:
    app_env["auth"].enabled = False  # 免鉴权，走 LOCAL_USER_ID（和收藏接口的测试一致）
    service = app_env["service"]
    song_id = _seed_song(service)

    def fake_fetch(disstid: str, timeout: float = 12.0) -> QQPlaylist:
        return QQPlaylist(
            disstid=disstid,
            name="测试歌单",
            cover="https://cover/x.jpg",
            songs=[QQTrack("晴天", "周杰伦"), QQTrack("不存在的歌", "无名氏")],
        )

    def fake_search(keyword: str, **kwargs):
        return [_item("晴天", "周杰伦", song_id)] if "晴天" in keyword else []

    monkeypatch.setattr(importer, "fetch_qq_playlist", fake_fetch)
    monkeypatch.setattr(service, "search", fake_search)

    response = client.post(
        "/api/import/qq",
        json={"url": "https://y.qq.com/n/ryqq_v2/playlist/9659393897"},
    )
    assert response.status_code == 202, response.text
    job_id = response.json()["job"]["id"]
    job = _wait_job(job_id)

    assert job["state"] == "done", job
    assert job["source_name"] == "测试歌单"
    assert job["total"] == 2 and job["matched"] == 1
    assert job["unmatched"][0]["title"] == "不存在的歌"
    assert job["playlist_id"], "匹配到歌就要建出歌单"

    playlist = client.get(f"/api/playlists/{job['playlist_id']}").json()
    assert playlist["name"] == "测试歌单"
    assert [song["name"] for song in playlist["items"]] == ["晴天"]
    assert playlist["items"][0]["id"] == song_id


def test_import_keeps_source_order_with_parallel_search(app_env, monkeypatch) -> None:
    """并发搜完仍按 QQ 歌单原顺序写：前面的搜得慢也不许乱序。"""
    app_env["auth"].enabled = False
    service = app_env["service"]
    tracks = [QQTrack(f"歌{index}", "歌手") for index in range(5)]
    delays = {f"歌{index}": 0.05 - index * 0.01 for index in range(5)}

    def fake_search(keyword: str, **kwargs):
        name = keyword.split(" ")[0]
        time.sleep(delays[name])
        return [{"id": f"t{name[-1]}", "name": name, "singers": "歌手"}]

    monkeypatch.setattr(
        importer,
        "fetch_qq_playlist",
        lambda disstid, timeout=12.0: QQPlaylist(disstid, "顺序", songs=tracks),
    )
    monkeypatch.setattr(service, "search", fake_search)

    response = client.post("/api/import/qq", json={"url": "https://y.qq.com/n/ryqq_v2/playlist/5"})
    job = _wait_job(response.json()["job"]["id"])
    assert job["matched"] == 5, job

    playlist = client.get(f"/api/playlists/{job['playlist_id']}").json()
    assert [song["name"] for song in playlist["items"]] == [track.title for track in tracks]


def test_import_without_match_removes_empty_playlist(app_env, monkeypatch) -> None:
    app_env["auth"].enabled = False
    service = app_env["service"]
    monkeypatch.setattr(
        importer,
        "fetch_qq_playlist",
        lambda disstid, timeout=12.0: QQPlaylist(disstid, "空歌单", songs=[QQTrack("不存在的歌", "无名氏")]),
    )
    monkeypatch.setattr(service, "search", lambda keyword, **kwargs: [])

    response = client.post("/api/import/qq", json={"url": "https://y.qq.com/n/ryqq_v2/playlist/2"})
    job = _wait_job(response.json()["job"]["id"])

    assert job["state"] == "done" and job["matched"] == 0
    assert job["playlist_id"] == "", "一首都没匹配上就别留空歌单"
    assert job["message"] == "没有匹配到任何歌曲"
    assert client.get("/api/playlists").json()["total"] == 0


def test_import_limits_concurrent_jobs(app_env, monkeypatch) -> None:
    app_env["auth"].enabled = False
    started, release = threading.Event(), threading.Event()

    def slow_fetch(disstid: str, timeout: float = 12.0) -> QQPlaylist:
        started.set()
        release.wait(5)
        return QQPlaylist(disstid, "慢歌单")

    monkeypatch.setattr(importer, "fetch_qq_playlist", slow_fetch)
    monkeypatch.setattr(importer, "MAX_ACTIVE_PER_USER", 1)

    first = client.post("/api/import/qq", json={"url": "https://y.qq.com/n/ryqq_v2/playlist/3"})
    assert first.status_code == 202
    assert started.wait(5), "任务应该已经跑起来"

    second = client.post("/api/import/qq", json={"url": "https://y.qq.com/n/ryqq_v2/playlist/4"})
    assert second.status_code == 429
    release.set()


def test_import_rejects_non_qq_url(app_env) -> None:
    app_env["auth"].enabled = False
    response = client.post("/api/import/qq", json={"url": "https://example.com/playlist/1"})
    assert response.status_code == 400
    assert "y.qq.com" in response.json()["detail"]


def test_import_unknown_job_is_404(app_env) -> None:
    app_env["auth"].enabled = False
    assert client.get("/api/import/nope").status_code == 404
    assert client.delete("/api/import/nope").status_code == 404


def test_cancel_marks_job_cancelled(app_env, monkeypatch) -> None:
    app_env["auth"].enabled = False
    started = threading.Event()
    release = threading.Event()

    def slow_fetch(disstid: str, timeout: float = 12.0) -> QQPlaylist:
        started.set()
        release.wait(5)
        return QQPlaylist(disstid=disstid, name="慢歌单")

    monkeypatch.setattr(importer, "fetch_qq_playlist", slow_fetch)
    response = client.post("/api/import/qq", json={"url": "https://y.qq.com/n/ryqq_v2/playlist/1"})
    job_id = response.json()["job"]["id"]
    assert started.wait(5), "任务应该已经跑起来"

    cancelled = client.delete(f"/api/import/{job_id}").json()["job"]
    assert cancelled["state"] == "cancelled"
    release.set()
