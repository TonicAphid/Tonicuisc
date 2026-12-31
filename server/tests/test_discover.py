"""推荐 / 听歌时长 / 歌单：存储与逻辑测试。

不走 HTTP（路由很薄，另有 ``test_routes_registered`` 兜注册），
用 conftest 里的 fakeredis ``storage`` 夹具，不联网、不依赖本机 Redis。
"""

from __future__ import annotations

import time
from types import SimpleNamespace

import pytest

from conftest import make_storage
from tonicuisc_server.core.song_ids import resolve_song_id
from tonicuisc_server.services.discover import DiscoverService
from tonicuisc_server.services.song_item import meta_to_item


@pytest.fixture
def storage(redis_client):
    """每个用例一个干净的 fakeredis（和 conftest 的 `_no_real_redis` 一致）。"""
    return make_storage(client=redis_client)


def _song(storage, song_id: str, name: str = "游京") -> str:
    storage.upsert_song(
        {"id": song_id, "source": "kuwo", "source_label": "酷我", "name": name},
        SimpleNamespace(),
    )
    return song_id


def _today() -> str:
    return time.strftime("%Y%m%d")


# ------------------------------------------------------------------ 听歌时长
def test_listen_accumulates_into_heatmap_and_ranking(storage) -> None:
    _song(storage, "kuwo:1")
    storage.record_listen("u1", "kuwo:1", 90)
    storage.record_listen("u1", "kuwo:1", 30)

    assert storage.user_listen_total("u1") == 120
    assert storage.user_heatmap("u1")[_today()] == 120
    hashed = resolve_song_id("kuwo:1")
    assert storage.hot_song_ids(10) == [hashed]
    assert storage.play_counts_of([hashed]) == {hashed: 2}

    heat = DiscoverService(storage).heatmap("u1")
    assert heat["total_seconds"] == 120
    assert heat["peak_seconds"] == 120
    assert heat["streak_days"] == 1
    assert heat["items"] == [{"date": _today(), "seconds": 120}]

    stats = DiscoverService(storage).stats("u1", top=3)
    assert stats["total_seconds"] == 120
    assert stats["days_listened"] == 1
    assert stats["top"][0]["id"] == hashed
    assert stats["top"][0]["listen_seconds"] == 120


def test_listen_report_is_capped(storage) -> None:
    """客户端谎报 10 小时也只能记 6 小时，否则榜单会被一条请求刷烂。"""
    _song(storage, "kuwo:1")
    assert storage.record_listen("u1", "kuwo:1", 10 * 3600) == 6 * 3600
    assert storage.record_listen("u1", "kuwo:1", -5) == 0


def test_heatmap_only_returns_window(storage) -> None:
    _song(storage, "kuwo:1")
    storage.client.hset(storage._listen_day_key("u1"), "20200101", 500)
    storage.record_listen("u1", "kuwo:1", 60)
    assert "20200101" not in storage.user_heatmap("u1", days=30)


def test_listen_ignores_identical_retry(storage) -> None:
    """同一条上报被重发（payload 一模一样）只认一次，别把总时长算两遍。"""
    _song(storage, "kuwo:1")

    assert storage.record_listen("u1", "kuwo:1", 60) == 60
    assert storage.record_listen("u1", "kuwo:1", 60) == 0, "两秒内一模一样的上报 = 重试"
    assert storage.user_listen_total("u1") == 60

    # 秒数不同就是「补报 / 更正」，该累加
    assert storage.record_listen("u1", "kuwo:1", 30) == 30
    assert storage.user_listen_total("u1") == 90


def test_hot_ranking_is_capped(storage, monkeypatch) -> None:
    """榜单要封顶：不封的话「被上报过的每一首歌」都会永久留在 zset 里。"""
    from tonicuisc_server.storage import listening as listening_module

    monkeypatch.setattr(listening_module, "HOT_KEEP", 3)
    for index in range(6):
        _song(storage, f"kuwo:{index}")
        storage.record_listen("u1", f"kuwo:{index}", (index + 1) * 10)

    hot = storage.client.zcard(storage.key("listen", "hot"))
    assert hot == 3, "只留分数最高的 3 首"
    # 留下的应该是秒数最多的那几首（榜单统一存哈希 id）
    assert storage.hot_song_ids(3) == [resolve_song_id("kuwo:5"), resolve_song_id("kuwo:4"), resolve_song_id("kuwo:3")]


# ------------------------------------------------------------------ 推荐
def test_recommend_shuffles_between_calls(storage) -> None:
    for index in range(20):
        _song(storage, f"kuwo:{index}", f"歌{index}")
        storage.record_listen("u1", f"kuwo:{index}", 60 * (index + 1))

    service = DiscoverService(storage)
    first = service.recommend(limit=5, seed=1)
    second = service.recommend(limit=5, seed=2)

    assert first["source"] == "hot"
    assert len(first["items"]) == 5
    # 同一个池子、不同 seed ⇒ 顺序不同（"每次刷新都不一样"）
    assert [item["id"] for item in first["items"]] != [item["id"] for item in second["items"]]
    # 带上热度，客户端可以显示"多少人听过"
    assert first["items"][0]["listen_seconds"] > 0


def test_recommend_cold_start_falls_back_to_recent(storage) -> None:
    """还没人听过时不能返回空列表，否则新部署的站看起来像坏了。"""
    for index in range(5):
        _song(storage, f"kuwo:c{index}")
    data = DiscoverService(storage).recommend(limit=3)
    assert data["source"] == "recent"
    assert len(data["items"]) == 3


def test_recommend_skips_missing_metadata(storage) -> None:
    """榜单里有 id、但歌曲元信息被裁掉了：跳过，不返回半条数据。"""
    _song(storage, "kuwo:1")
    storage.record_listen("u1", "kuwo:1", 10)
    # 幽灵条目分数更高，排在最前；它没有元信息，必须被跳过
    storage.client.zincrby(storage._listen_hot_key(), 100, "kuwo:ghost")
    data = DiscoverService(storage).recommend(limit=5)
    assert [item["id"] for item in data["items"]] == [resolve_song_id("kuwo:1")]


# ------------------------------------------------------------------ 歌单
def test_private_playlist_is_invisible_to_others(storage) -> None:
    playlist = storage.create_playlist("u1", "夜间循环")
    pid = playlist["id"]
    assert playlist["public"] is False
    assert playlist["count"] == 0

    assert storage.get_playlist(pid, viewer_id="u1") is not None
    assert storage.get_playlist(pid, viewer_id="u2") is None  # 对别人 = 不存在

    storage.update_playlist("u1", pid, public=True)
    shared = storage.get_playlist(pid, viewer_id="u2")
    assert shared is not None and shared["public"] is True
    assert [item["id"] for item in storage.search_public_playlists("夜间")] == [pid]

    storage.update_playlist("u1", pid, public=False)
    assert storage.search_public_playlists("夜间") == []


def test_playlist_items_are_idempotent(storage) -> None:
    _song(storage, "kuwo:9", "叶黄退入长秋")
    item = meta_to_item("kuwo:9", storage.song_meta("kuwo:9"))
    pid = storage.create_playlist("u1", "通勤")["id"]

    storage.add_playlist_item("u1", pid, item)
    storage.add_playlist_item("u1", pid, item)  # 重复加不加第二条

    playlist = storage.get_playlist(pid, viewer_id="u1", with_items=True)
    assert playlist["count"] == 1
    assert playlist["items"][0]["name"] == "叶黄退入长秋"

    assert storage.remove_playlist_item("u1", pid, "kuwo:9") is True
    assert storage.get_playlist(pid, viewer_id="u1")["count"] == 0
    assert storage.remove_playlist_item("u1", pid, "kuwo:9") is False


def test_playlist_cover_uses_first_song(storage) -> None:
    """歌单封面 = 第一首歌的封面，列表接口直接带上，客户端不用再拉详情。"""
    pid = storage.create_playlist("u1", "封面")["id"]
    assert storage.get_playlist(pid, viewer_id="u1")["cover"] == ""

    storage.add_playlist_item("u1", pid, {"id": "kuwo:1", "name": "第一首", "cover_url": "https://cover/1.jpg"})
    storage.add_playlist_item("u1", pid, {"id": "kuwo:2", "name": "第二首", "cover_url": "https://cover/2.jpg"})

    playlist = storage.get_playlist(pid, viewer_id="u1")
    assert playlist["cover"] == "https://cover/1.jpg", "封面取第一首，不随后加的歌变"
    assert storage.user_playlists("u1")[0]["cover"] == "https://cover/1.jpg", "列表接口也要带封面"

    storage.remove_playlist_item("u1", pid, "kuwo:1")
    assert storage.get_playlist(pid, viewer_id="u1")["cover"] == "https://cover/2.jpg"


def test_only_owner_can_modify(storage) -> None:
    pid = storage.create_playlist("u1", "私密")["id"]
    assert storage.update_playlist("u2", pid, name="改名") is None
    assert storage.delete_playlist("u2", pid) is False
    assert storage.add_playlist_item("u2", pid, {"id": "kuwo:x"}) is None
    assert storage.remove_playlist_item("u2", pid, "kuwo:x") is False

    assert storage.user_playlists("u2") == []
    assert storage.user_playlists("u1")[0]["id"] == pid
    assert storage.delete_playlist("u1", pid) is True
    assert storage.get_playlist(pid) is None


def test_playlist_search_matches_name_and_hides_private(storage) -> None:
    a = storage.create_playlist("u1", "深夜钢琴", public=True)["id"]
    b = storage.create_playlist("u1", "深夜摇滚", public=False)["id"]
    storage.create_playlist("u2", "通勤", public=True)

    hits = {item["id"] for item in storage.search_public_playlists("深夜")}
    assert a in hits
    assert b not in hits  # 私密歌单永远搜不到
    assert len(storage.search_public_playlists("")) == 2  # 空查询 = 最新公开歌单


# ------------------------------------------------------------------ 路由
def test_routes_registered() -> None:
    from tonicuisc_server.api import app as fastapi_app

    # 新版 FastAPI 的 app.routes 里放的是「被包含的 router」包装对象，
    # 没有 .path；要拿真实路径得看 OpenAPI（它一定是拍平的）。
    paths = set(fastapi_app.openapi()["paths"])
    expected = {
        "/api/recommend",
        "/api/listen",
        "/api/stats/heatmap",
        "/api/stats/listen",
        "/api/playlists",
        "/api/playlists/search",
        "/api/playlists/{playlist_id}",
        "/api/playlists/{playlist_id}/items",
        "/api/playlists/{playlist_id}/reorder",
        "/api/discover/personal",
    }
    assert expected <= paths


def test_personal_discover_and_playlist_reorder(storage) -> None:
    for i in range(1, 6):
        _song(storage, f"kw:{i}", name=f"歌{i}")
    storage.record_listen("u1", "kw:3", 300)
    storage.record_listen("u1", "kw:1", 120)
    storage.add_to_library("u1", "like", "kw:2")

    disc = DiscoverService(storage)
    p1 = disc.personal("u1", frequent_limit=5, daily_limit=5, date_key="2026-12-31")
    p2 = disc.personal("u1", frequent_limit=5, daily_limit=5, date_key="2026-12-31")
    assert p1["date"] == "2026-12-31"
    assert [item["name"] for item in p1["frequent"][:2]] == ["歌3", "歌1"]
    assert [item["id"] for item in p1["daily"]] == [item["id"] for item in p2["daily"]]
    assert len(p1["daily"]) == 5

    pl = storage.create_playlist("u1", "我的重排测试")
    for i in range(1, 4):
        sid = resolve_song_id(f"kw:{i}")
        storage.add_playlist_item("u1", pl["id"], {"id": sid, "name": f"歌{i}"})

    reordered = storage.reorder_playlist_items(
        "u1",
        pl["id"],
        [resolve_song_id("kw:3"), resolve_song_id("kw:1")],
    )
    assert reordered is not None
    detail = storage.get_playlist(pl["id"], viewer_id="u1", with_items=True)
    assert detail is not None
    assert [item["name"] for item in detail["items"]] == ["歌3", "歌1", "歌2"]
