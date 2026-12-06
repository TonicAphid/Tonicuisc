"""``/api/cache`` 接口：查缓存、直发文件、按需补缓存。"""

from __future__ import annotations

from pathlib import Path
from types import SimpleNamespace

from fastapi.testclient import TestClient

from tonicuisc_server.api import app
from tonicuisc_server.auth import hash_key, new_api_key
from tonicuisc_server.core.song_ids import public_song_id

client = TestClient(app)

SOURCE = "KuwoMusicClient"


def _headers(store) -> dict[str, str]:
    key = new_api_key()
    store.create_device(name="缓存测试", key_hash=hash_key(key))
    return {"X-API-Key": key}


def _song(app_env, identifier: str = "123", ext: str = "mp3"):
    """入库一首歌，并返回 (对外 id, 缓存路径)。"""
    service = app_env["service"]
    song = SimpleNamespace(source=SOURCE, identifier=identifier, ext=ext)
    song_id = public_song_id(SOURCE, identifier)
    service.storage.upsert_song({"id": song_id, "source": SOURCE, "ext": ext}, song)
    return song_id, service.cache_path(song)


def test_cache_hit_serves_file_with_range(app_env) -> None:
    song_id, target = _song(app_env)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(b"0123456789")
    headers = _headers(app_env["store"])

    resp = client.get(f"/api/cache/{song_id}", headers=headers)
    assert resp.status_code == 200, resp.text
    assert resp.content == b"0123456789"
    assert resp.headers["x-tonicuisc-stream"] == "cache"
    assert resp.headers["x-tonicuisc-cached"] == "1"
    assert resp.headers["accept-ranges"] == "bytes"

    part = client.get(f"/api/cache/{song_id}", headers={**headers, "Range": "bytes=2-4"})
    assert part.status_code == 206, part.text
    assert part.content == b"234"
    assert part.headers["content-range"] == "bytes 2-4/10"


def test_cache_head_reports_existence_without_body(app_env) -> None:
    song_id, target = _song(app_env)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(b"0123456789")
    headers = _headers(app_env["store"])

    hit = client.head(f"/api/cache/{song_id}", headers=headers)
    assert hit.status_code == 200, hit.text
    assert hit.content == b""
    assert hit.headers["content-length"] == "10"
    assert hit.headers["x-tonicuisc-cached"] == "1"

    miss_id, _ = _song(app_env, identifier="2")
    miss = client.head(f"/api/cache/{miss_id}", headers=headers)
    assert miss.status_code == 404
    assert miss.headers["x-tonicuisc-cached"] == "0"


def test_cache_miss_is_404_not_cached(app_env) -> None:
    song_id, _target = _song(app_env)
    resp = client.get(f"/api/cache/{song_id}", headers=_headers(app_env["store"]))
    assert resp.status_code == 404
    assert resp.json()["reason"] == "not-cached"
    assert resp.headers["x-tonicuisc-cached"] == "0"


def test_cache_unknown_song_is_404_unknown(app_env) -> None:
    headers = _headers(app_env["store"])
    resp = client.get(f"/api/cache/{public_song_id(SOURCE, 'nope')}", headers=headers)
    assert resp.status_code == 404
    assert resp.json()["reason"] == "unknown"


def test_cache_batch_reports_three_buckets(app_env) -> None:
    cached_id, target = _song(app_env, identifier="1")
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(b"123456")
    missing_id, _ = _song(app_env, identifier="2")
    unknown_id = public_song_id(SOURCE, "999")

    resp = client.get(
        "/api/cache",
        params={"ids": f"{cached_id},{missing_id},{unknown_id},{cached_id}"},
        headers=_headers(app_env["store"]),
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert [item["id"] for item in body["cached"]] == [cached_id]
    assert body["cached"][0]["bytes"] == 6
    assert body["cached"][0]["ext"] == "mp3"
    assert body["missing"] == [missing_id]
    assert body["unknown"] == [unknown_id]


def test_cache_batch_caps_ids(app_env) -> None:
    """一次问太多首只处理前 200 个（防止被刷）。"""
    from tonicuisc_server.api.routes.cache import MAX_IDS

    ids = ",".join(public_song_id(SOURCE, str(index)) for index in range(MAX_IDS + 20))
    resp = client.get("/api/cache", params={"ids": ids}, headers=_headers(app_env["store"]))
    assert resp.status_code == 200
    body = resp.json()
    assert len(body["unknown"]) == MAX_IDS


def test_cache_stats_counts_audio_only(app_env, tmp_path) -> None:
    service = app_env["service"]
    _song_id, target = _song(app_env)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(b"x" * 11)
    target.with_suffix(".lrc").write_text("歌词", encoding="utf-8")
    (target.parent / "half.part").write_bytes(b"y" * 5)

    resp = client.get("/api/cache/stats", headers=_headers(app_env["store"]))
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["count"] == 1
    # 音频 + 歌词都算占用，半截的 .part 不算
    assert body["bytes"] == 11 + len("歌词".encode())
    assert body["dir"] == str(service.files_dir)


def test_fill_says_cached_when_file_exists(app_env) -> None:
    song_id, target = _song(app_env)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(b"abc")

    resp = client.post(f"/api/cache/{song_id}", headers=_headers(app_env["store"]))
    assert resp.status_code == 200, resp.text
    assert resp.json()["status"] == "cached"


def test_fill_rejects_unknown_song(app_env) -> None:
    resp = client.post(
        f"/api/cache/{public_song_id(SOURCE, 'nope')}",
        headers=_headers(app_env["store"]),
    )
    assert resp.status_code == 404
    assert resp.json()["status"] == "unknown"


def test_fill_queues_without_touching_network(app_env, monkeypatch) -> None:
    """补缓存只入队，不等下载；池子是假的，测试里不会真的联网。"""
    song_id, _target = _song(app_env)
    queued: list[str] = []

    class _Pool:
        def submit(self, fn, item_id):  # noqa: ANN001, ANN202
            queued.append(item_id)

    monkeypatch.setattr(app_env["service"], "_ensure_cache_pool", lambda: _Pool())

    resp = client.post(f"/api/cache/{song_id}", headers=_headers(app_env["store"]))
    assert resp.status_code == 202, resp.text
    assert resp.json()["status"] == "queued"
    assert queued == [song_id]


def test_fill_refuses_to_compete_with_relay(app_env) -> None:
    """有流正在中转时不补缓存：3M 出口上不能抢播放带宽。"""
    song_id, _target = _song(app_env)
    service = app_env["service"]
    service._enter_relay()
    try:
        resp = client.post(f"/api/cache/{song_id}", headers=_headers(app_env["store"]))
    finally:
        service._exit_relay()
    assert resp.status_code == 409
    assert resp.json()["status"] == "busy"


def test_cache_paths_require_auth(app_env) -> None:
    resp = client.get("/api/cache")
    assert resp.status_code == 401
    resp = client.get(f"/api/cache/{public_song_id(SOURCE, '1')}")
    assert resp.status_code == 401


def test_cached_info_does_not_download(app_env, monkeypatch) -> None:
    """查询路径绝对不能触发联网下载。"""
    song_id, _target = _song(app_env)
    service = app_env["service"]

    def boom(item_id: str) -> Path:
        raise AssertionError("cached_info 不该调用 ensure_file")

    monkeypatch.setattr(service, "ensure_file", boom)
    assert service.cached_info(song_id) is None


def test_cache_throttled_range_and_rate_limit(app_env, monkeypatch) -> None:
    """限速下 Range / 206 / 416 / HEAD 保持完整语义，且大块发送确实受速率控制。"""
    import dataclasses
    import time

    from tonicuisc_server.api.routes import cache as cache_route

    song_id, target = _song(app_env)
    payload = bytes(range(256)) * 1024  # 256 KB
    target.write_bytes(payload)
    headers = _headers(app_env["store"])

    # 1. 合法 Range：206 + Content-Range + 精确字节切片
    r206 = client.get(f"/api/cache/{song_id}", headers={**headers, "Range": "bytes=100-299"})
    assert r206.status_code == 206
    assert r206.headers["Content-Range"] == f"bytes 100-299/{len(payload)}"
    assert r206.content == payload[100:300]

    # 2. 非法 Range：416
    r416 = client.get(f"/api/cache/{song_id}", headers={**headers, "Range": "bytes=9999999-"})
    assert r416.status_code == 416

    # 3. HEAD 不回 body
    rhead = client.head(f"/api/cache/{song_id}", headers=headers)
    assert rhead.status_code == 200
    assert rhead.headers["Content-Length"] == str(len(payload))
    assert rhead.content == b""

    # 4. 限速 0.5 MB/s 下，发 256KB（首块 64KB 零等待，剩余 192KB 约需 ~0.38s）
    monkeypatch.setattr(
        cache_route,
        "SETTINGS",
        dataclasses.replace(cache_route.SETTINGS, cache_rate_limit_mb=0.5),
    )
    started = time.monotonic()
    rfull = client.get(f"/api/cache/{song_id}", headers=headers)
    elapsed = time.monotonic() - started
    assert rfull.status_code == 200
    assert rfull.content == payload
    assert elapsed >= 0.35
