"""接口测试：设备码登录 + API Key 校验。不联网、不需要 musicdl。"""

from __future__ import annotations

from fastapi.testclient import TestClient

from tonicuisc_server.api import app

client = TestClient(app)

CODE = "A1B1-C1D1"
SECRET = "poll-secret-abcdefgh"


def _start(code: str = CODE, secret: str = SECRET, name: str = "测试机"):
    return client.post("/api/device/start", json={"user_code": code, "poll_secret": secret, "name": name})


def _status(code: str = CODE, secret: str = SECRET) -> dict:
    resp = client.post("/api/device/status", json={"user_code": code, "poll_secret": secret})
    assert resp.status_code == 200, resp.text
    return resp.json()


def _web(form: dict) -> str:
    resp = client.post("/login", data=form)
    assert resp.status_code == 200, resp.text
    return resp.text


def _login_via_web(code: str = CODE, username: str = "aphid", password: str = "hunter2x") -> None:
    _start(code=code)
    assert "登录账户" in _web({"action": "lookup", "user_code": code})
    assert "已批准" in _web({"action": "register", "user_code": code, "username": username, "password": password})


from tonicuisc_server.api.routes import media


def test_health_is_public(app_env) -> None:
    resp = client.get("/api/health")
    assert resp.status_code == 200
    assert resp.json()["auth"] == "enabled"


def test_health_alias_is_public(app_env) -> None:
    """/health 是 /api/health 的兼容别名：本机探活按约定打它，不该再刷屏 404。"""
    resp = client.get("/health")
    assert resp.status_code == 200, resp.text
    assert resp.json()["status"] == "ok"


def test_api_requires_key(app_env) -> None:
    for path in ("/api/sources", "/api/history", "/api/devices", "/api/me"):
        assert client.get(path).status_code == 401, path


def test_login_page_is_public(app_env) -> None:
    resp = client.get("/login")
    assert resp.status_code == 200
    assert "设备码" in resp.text
    assert resp.headers["cache-control"] == "no-store"


def test_login_page_does_not_list_accounts(app_env) -> None:
    """登录页不能把服务器上的账户列出来。"""
    _login_via_web(username="aphid", password="hunter2x")
    code = "C3D3-E3F3"
    _start(code=code)
    page = _web({"action": "lookup", "user_code": code})
    assert 'type="radio"' not in page
    assert 'name="username" type="text"' in page
    assert "注册新账户" in page

def test_full_device_login_flow(app_env) -> None:
    started = _start()
    assert started.status_code == 200
    body = started.json()
    assert body["user_code"] == CODE and body["login_path"] == "/login"
    assert body["expires_in"] > 0

    assert _status()["status"] == "pending"

    # 登录页：先输设备码，看不到任何已有账户名，用户名靠自己填
    page = _web({"action": "lookup", "user_code": "a1b1c1d1"})  # 手输大小写、无横杠也能认
    assert "登录账户" in page and "注册新账户" in page
    assert 'type="radio"' not in page and "aphid" not in page

    # 注册并批准
    assert "已批准" in _web({"action": "register", "user_code": CODE, "username": "aphid", "password": "hunter2x"})

    approved = _status()
    assert approved["status"] == "approved"
    assert approved["username"] == "aphid"
    api_key = approved["api_key"]
    assert len(api_key) >= 32

    # key 只能取一次
    assert _status()["status"] == "claimed"

    headers = {"X-API-Key": api_key}
    assert client.get("/api/sources", headers=headers).status_code == 200
    me = client.get("/api/me", headers=headers).json()
    assert me["username"] == "aphid" and me["device_name"] == "测试机"


def test_existing_account_flow(app_env) -> None:
    _login_via_web(username="aphid", password="hunter2x")
    client.post("/api/device/status", json={"user_code": CODE, "poll_secret": SECRET})

    second = "B2C2-D2E2"
    _start(code=second, name="第二台")
    page = _web({"action": "lookup", "user_code": second})
    assert "登录账户" in page

    # 密码错
    wrong = _web({"action": "login_existing", "user_code": second, "username": "aphid", "password": "bad"})
    assert "用户名或密码不对" in wrong

    ok = _web({"action": "login_existing", "user_code": second, "username": "aphid", "password": "hunter2x"})
    assert "已批准" in ok
    assert _status(second)["username"] == "aphid"


def test_password_bruteforce_is_rate_limited(app_env) -> None:
    _login_via_web(username="aphid", password="hunter2x")
    second = "D4E4-F4G4"
    _start(code=second)

    # 5 次密码错误后进入锁定
    for _ in range(5):
        _web({"action": "login_existing", "user_code": second, "username": "aphid", "password": "bad"})

    locked = _web({"action": "login_existing", "user_code": second, "username": "aphid", "password": "bad"})
    assert "请求太频繁" in locked

    # 就算密码对了，锁定期内也进不去
    still_locked = _web({"action": "login_existing", "user_code": second, "username": "aphid", "password": "hunter2x"})
    assert "请求太频繁" in still_locked


def test_device_start_is_rate_limited(app_env) -> None:
    from tonicuisc_server.api.limiters import device_start_limiter

    device_start_limiter.reset()
    for index in range(device_start_limiter.limit):
        code = f"A{index:03d}-B{index:03d}"[:9]
        client.post("/api/device/start", json={"user_code": code, "poll_secret": "secret-value-1", "name": "x"})

    blocked = client.post(
        "/api/device/start", json={"user_code": "Z9Z9-Z9Z9", "poll_secret": "secret-value-1", "name": "x"}
    )
    assert blocked.status_code == 429
    assert "Retry-After" in blocked.headers


def test_wrong_poll_secret_gets_nothing(app_env) -> None:
    _start()
    assert _status(secret="another-secret-value")["status"] == "expired"


def test_device_code_collision_is_rejected(app_env) -> None:
    assert _start().status_code == 200
    assert _start(name="撞码的").status_code == 409


def test_expired_code_cannot_be_approved(app_env) -> None:
    _start()
    app_env["auth"].ttl = -1  # 只在生成时用，这里直接把已有请求改成过期
    request = app_env["store"].get_device_request(CODE)
    # 直接把这条请求的过期时间改成 0（Redis 里就是个 hash 字段）
    app_env["store"].client.hset(app_env["store"].key("dreq", CODE), "expires_at", "0")
    assert request is not None

    page = _web({"action": "lookup", "user_code": CODE})
    assert "不存在或已过期" in page


def test_revoked_device_is_locked_out(app_env) -> None:
    _login_via_web()
    api_key = _status()["api_key"]
    headers = {"X-API-Key": api_key}

    devices = client.get("/api/devices", headers=headers).json()["items"]
    assert devices and devices[0]["current"] is True
    assert devices[0]["username"] == "aphid"
    assert devices[0]["revoked"] is False

    device_id = devices[0]["id"]
    assert client.delete(f"/api/devices/{device_id}", headers=headers).status_code == 200
    assert client.get("/api/sources", headers=headers).status_code == 401


def test_delete_device_removes_it_from_list(app_env) -> None:
    """吊销 = 真删除：列表里不再出现，被吊销设备的 key 立刻失效。"""
    _login_via_web()  # 设备 A（本机）
    key_a = _status()["api_key"]
    headers = {"X-API-Key": key_a}

    second = "B2C2-D2E2"
    _start(code=second, name="备用机")
    _web({"action": "login_existing", "user_code": second, "username": "aphid", "password": "hunter2x"})
    key_b = _status(second)["api_key"]

    items = client.get("/api/devices", headers=headers).json()["items"]
    assert len(items) == 2
    target = next(item for item in items if not item["current"])

    assert client.delete(f"/api/devices/{target['id']}", headers=headers).status_code == 200

    remaining = client.get("/api/devices", headers=headers).json()["items"]
    assert [item["id"] for item in remaining] == [items[0]["id"]]
    assert all(item["revoked"] is False for item in remaining)

    # 被删掉的设备：key 立刻失效
    assert client.get("/api/sources", headers={"X-API-Key": key_b}).status_code == 401
    # 删除不存在的设备
    assert client.delete(f"/api/devices/{target['id']}", headers=headers).status_code == 404


def test_devices_fields_are_booleans(app_env) -> None:
    """客户端按布尔判断，服务端不能返回 0/1。"""
    _login_via_web()
    headers = {"X-API-Key": _status()["api_key"]}
    items = client.get("/api/devices", headers=headers).json()["items"]
    assert items
    for item in items:
        assert isinstance(item["revoked"], bool)
        assert isinstance(item["current"], bool)


def test_cleanup_removes_orphan_devices(app_env) -> None:
    """旧版配对流程留下的、没有关联账户的设备可以被清掉。"""
    _login_via_web()
    api_key = _status()["api_key"]

    app_env["store"].create_device(name="旧设备", key_hash="x" * 64)  # user_id 为空
    devices = client.get("/api/devices", headers={"X-API-Key": api_key}).json()["items"]
    assert len(devices) == 2
    assert any(item["username"] is None for item in devices)

    removed = app_env["store"].delete_devices(without_user=True)
    assert removed == 1
    remaining = client.get("/api/devices", headers={"X-API-Key": api_key}).json()["items"]
    assert len(remaining) == 1 and remaining[0]["username"] == "aphid"


def test_search_validation_after_auth(app_env) -> None:
    _login_via_web()
    headers = {"X-API-Key": _status()["api_key"]}
    assert client.get("/api/search", params={"keyword": ""}, headers=headers).status_code == 422
    assert client.get("/api/lyric/migu:0", headers=headers).status_code == 404


def test_update_endpoint_is_public(app_env, monkeypatch) -> None:
    """落地页在登录前就要显示版本号，所以 /api/update 不能要设备 key。"""
    from tonicuisc_server.api.routes import update as update_route

    class _FakeUpdates:
        def check(self, *args, **kwargs) -> dict:
            return {"supported": True, "latest": "1.0.0", "asset": None}

    monkeypatch.setattr(update_route, "get_update_service", lambda: _FakeUpdates())
    resp = client.get("/api/update", params={"platform": "windows", "arch": "x64"})
    assert resp.status_code == 200, resp.text
    assert resp.json()["latest"] == "1.0.0"


# ------------------------------------------------------- 播放流：未缓存时的跳转
class _FakeUpstream:
    """假的音源响应：只为验证 Range 有没有透传、206 有没有原样转发。"""

    def __init__(self, status_code: int, body: bytes = b"", headers: dict | None = None) -> None:
        self.status_code = status_code
        self.headers = headers or {}
        self._body = body
        self.closed = False

    def iter_content(self, chunk_size: int = 1024):
        yield self._body

    def close(self) -> None:
        self.closed = True


def test_stream_seek_forwards_range_when_not_cached(app_env, monkeypatch) -> None:
    """没缓存时拖动进度条：Range 要透给音源，206 要原样转回给播放器。

    以前这里不管 Range 一律 200 + ``Accept-Ranges: none``，播放器跳不动，
    只能把进度条弹回 0——「拖一下就回到开头」就是这么来的。
    """
    from pathlib import Path

    service = app_env["service"]
    seen: dict = {}
    fake = _FakeUpstream(
        206,
        b"xyz",
        {"content-range": "bytes 100-102/1000", "content-length": "3"},
    )

    def fake_open(item_id: str, *, range_header: str | None = None):
        seen["range"] = range_header
        return fake, Path("song.mp3"), Path("song.mp3.part")

    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(service, "open_upstream", fake_open)

    _login_via_web()
    headers = {"X-API-Key": _status()["api_key"], "Range": "bytes=100-"}
    resp = client.get("/api/stream/kw:1", headers=headers)

    assert resp.status_code == 206, resp.text
    assert resp.headers["content-range"] == "bytes 100-102/1000"
    assert resp.headers["accept-ranges"] == "bytes"
    assert seen["range"] == "bytes=100-"
    assert fake.closed, "上游响应要关掉，别把连接池占着"


def test_stream_cached_file_is_served_with_range_support(app_env, monkeypatch, tmp_path) -> None:
    """已缓存的歌：用 FileResponse 发，Range 要能跳（206 + Content-Range）。

    以前用 Python 逐块 read + StreamingResponse，3M 带宽的机器上"老慢"，
    换成 FileResponse 后由 Starlette 处理 Range，发送也更省内存。
    """
    from pathlib import Path

    service = app_env["service"]
    blob = tmp_path / "cached.flac"
    blob.write_bytes(b"0123456789")

    monkeypatch.setattr(service, "cached_file", lambda item_id: Path(blob))
    # 直链要 Referer → 跳不了 → 才轮到本地缓存这条路
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {
            "url": "https://cdn.test/x.mp3",
            "headers": {"Referer": "https://kuwo.cn"},
            "ext": "mp3",
        },
    )

    _login_via_web()
    key = _status()["api_key"]

    # 整段
    resp = client.get("/api/stream/kw:cache", headers={"X-API-Key": key})
    assert resp.status_code == 200, resp.text
    assert resp.headers["accept-ranges"] == "bytes"
    assert resp.headers["x-tonicuisc-stream"] == "cache"
    assert resp.content == b"0123456789"

    # 跳着要：必须 206 + Content-Range，否则进度条拖不动
    resp = client.get(
        "/api/stream/kw:cache",
        headers={"X-API-Key": key, "Range": "bytes=2-5"},
    )
    assert resp.status_code == 206, resp.text
    assert resp.headers["content-range"] == "bytes 2-5/10"
    assert resp.content == b"2345"


def test_stream_malformed_range_is_400_not_500(app_env, monkeypatch, tmp_path) -> None:
    """Range 是垃圾（``bytes=abc`` / ``bytes=5-3``）时不能 500。

    现在分片由 Starlette 的 FileResponse 处理（旧的手写 ``parse_range`` 已删掉），
    它对畸形头回 400、对越界回 416——客户端能看懂，服务端也不会炸。
    """
    from pathlib import Path

    service = app_env["service"]
    blob = tmp_path / "cached.mp3"
    blob.write_bytes(b"0123456789")
    monkeypatch.setattr(service, "cached_file", lambda item_id: Path(blob))
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {
            "url": "https://cdn.test/x.mp3",
            "headers": {"Referer": "https://kuwo.cn"},
            "ext": "mp3",
        },
    )

    _login_via_web()
    key = _status()["api_key"]

    for header in ("bytes=abc", "bytes=0-xyz", "bytes="):
        resp = client.get("/api/stream/kw:bad", headers={"X-API-Key": key, "Range": header})
        assert resp.status_code in (200, 400), resp.status_code
        assert resp.status_code != 500

    resp = client.get("/api/stream/kw:bad", headers={"X-API-Key": key, "Range": "bytes=999-1000"})
    assert resp.status_code == 416, resp.text
    assert resp.headers["content-range"] == "bytes */10"


def test_stream_206_without_content_range_is_not_cached(app_env, monkeypatch, tmp_path) -> None:
    """上游回 206 却**不带** Content-Range 时，绝不能把这段分片写进整首缓存。

    旧逻辑要求「有 Content-Range 才透传」，没有就掉进 relay 分支，把「从第 100
    字节开始的后半段」replace 成整首缓存——那首歌从此永久坏掉（时长错、开头爆音）。
    """
    from pathlib import Path

    service = app_env["service"]
    calls: dict[str, object] = {}
    fake = _FakeUpstream(206, b"xyz", {"content-length": "3"})  # 故意没有 content-range
    target = tmp_path / "kw_1.mp3"

    def fake_open(item_id: str, *, range_header: str | None = None):
        calls["range"] = range_header
        return fake, target, target.with_name("kw_1.mp3.part")

    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(service, "open_upstream", fake_open)
    # 这条测试只关心「拿不到整首时怎么处理分片」，先不让它 302 到 CDN
    async def _no_redirect(*_args, **_kwargs):
        return None

    monkeypatch.setattr(media, "_try_redirect", _no_redirect)
    # 真 relay 会成为证据：走到它就说明这段分片被写进缓存了
    monkeypatch.setattr(
        service,
        "relay",
        lambda response, tgt, temp: (_ for _ in ()).throw(AssertionError("分片不该走 relay 写缓存")),
    )

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get("/api/stream/kw:1", headers={"X-API-Key": key, "Range": "bytes=100-"})

    assert resp.status_code == 206, resp.text
    assert resp.content == b"xyz"
    assert calls["range"] == "bytes=100-"
    assert not target.exists(), "分片响应不能落成整首缓存"


def test_stream_serves_local_copy_when_url_is_stale(app_env, monkeypatch, tmp_path) -> None:
    """本地有整首、直链又过期了 → 别再 302。

    跳过去播放器必然先失败一次再回退；直发文件既快又不会让用户听到一次卡顿。
    注意这是**唯一**会放弃 302 的情况：没缓存时仍旧优先跳 CDN（省那 3M 出口）。
    """
    from pathlib import Path

    service = app_env["service"]
    blob = tmp_path / "stale.flac"
    blob.write_bytes(b"0123456789")

    monkeypatch.setattr(service, "cached_file", lambda item_id: Path(blob))
    monkeypatch.setattr(service, "is_url_stale", lambda item_id: True)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: (_ for _ in ()).throw(AssertionError("过期链接不该再拿去 302")),
    )

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get("/api/stream/kw:stale", headers={"X-API-Key": key}, follow_redirects=False)

    assert resp.status_code == 200, resp.text
    assert resp.headers["x-tonicuisc-stream"] == "cache"
    assert resp.content == b"0123456789"


def test_stream_cache_param_skips_redirect(app_env, monkeypatch, tmp_path) -> None:
    """显式 ?cache=1：本地有整首时直接发文件，不再 302。"""
    blob = tmp_path / "cached.flac"
    blob.write_bytes(b"0123456789")
    service = app_env["service"]
    monkeypatch.setattr(service, "cached_file", lambda item_id: blob)
    monkeypatch.setattr(service, "is_url_stale", lambda item_id: False)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: (_ for _ in ()).throw(AssertionError("cache=1 不该再 302")),
    )

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:cache",
        params={"cache": "1"},
        headers={"X-API-Key": key},
        follow_redirects=False,
    )
    assert resp.status_code == 200, resp.text
    assert resp.headers["x-tonicuisc-stream"] == "cache"
    assert resp.content == b"0123456789"


def test_stream_default_redirects_and_schedules_cache_fill(app_env, monkeypatch) -> None:
    """默认仍走 302；首次播放没缓存时按配置安排后台补缓存。"""
    filled: list[str] = []
    service = app_env["service"]
    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(service, "cache_played_async", filled.append)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {"url": "https://cdn.test/x.mp3", "headers": {}, "ext": "mp3"},
    )

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:new", headers={"X-API-Key": key}, follow_redirects=False
    )
    assert resp.status_code == 302, resp.text
    assert resp.headers["x-tonicuisc-stream"] == "redirect"
    assert filled == ["kw:new"]


def test_listen_rejects_song_that_was_never_seen(app_env) -> None:
    """上报接口不能被当成「往榜单里塞任意 id」的入口（zset 会无限膨胀）。"""
    _login_via_web()
    key = _status()["api_key"]

    resp = client.post(
        "/api/listen",
        json={"song_id": "kuwo:never-searched", "seconds": 30},
        headers={"X-API-Key": key},
    )
    assert resp.status_code == 404, resp.text


def test_stream_redirects_to_cdn_when_no_special_headers(app_env, monkeypatch) -> None:
    """未缓存 + 直链零特殊头：302 到 CDN，一个字节都不经过服务器。

    3M 带宽的机器上这是最省流量的路：客户端自己去连 CDN。
    必须用 302 不是 301——直链会过期，301 被缓存后就再也换不了新链接。
    """
    service = app_env["service"]
    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {"url": "https://cdn.test/x.mp3", "headers": {}, "ext": "mp3"},
    )

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:1", headers={"X-API-Key": key}, follow_redirects=False
    )
    assert resp.status_code == 302, resp.text
    assert resp.headers["location"] == "https://cdn.test/x.mp3"
    # 标识头：一眼看出这条流走的是哪条路（redirect / cache / relay）
    assert resp.headers["x-tonicuisc-stream"] == "redirect"


def test_stream_redirects_even_when_song_is_cached(app_env, monkeypatch) -> None:
    """本地已经缓存过这首歌：也照样 302 到 CDN。

    服务器只有 3M 带宽——「从磁盘发」也在挤这 3M。能跳就绝不从自己口出去。
    缓存只留给「直链要 Referer、跳不了」的音源兜底。
    """
    from pathlib import Path

    service = app_env["service"]
    blob = Path("cached.flac")  # 只要 cached_file 返回非 None 即可
    monkeypatch.setattr(service, "cached_file", lambda item_id: blob)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {"url": "https://cdn.test/x.mp3", "headers": {}, "ext": "mp3"},
    )

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:1", headers={"X-API-Key": key}, follow_redirects=False
    )
    assert resp.status_code == 302, resp.text
    assert resp.headers["location"] == "https://cdn.test/x.mp3"
    # 标识头：一眼看出这条流走的是哪条路（redirect / cache / relay）
    assert resp.headers["x-tonicuisc-stream"] == "redirect"


def test_stream_upgrades_redirect_to_https_for_https_clients(app_env, monkeypatch) -> None:
    """页面在 https 上时，302 的目标也必须是 https。

    跳到 http:// 会被浏览器当**混合内容**掐掉：媒体请求显示「已取消」，
    播放直接失败（这是真机上遇到过的现象）。
    """
    service = app_env["service"]
    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {"url": "http://cdn.test/x.mp3", "headers": {}, "ext": "mp3"},
    )
    monkeypatch.setattr(media, "_host_supports_https", lambda url: True)

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:1",
        headers={"X-API-Key": key, "X-Forwarded-Proto": "https"},
        follow_redirects=False,
    )
    assert resp.status_code == 302, resp.text
    assert resp.headers["location"] == "https://cdn.test/x.mp3"
    # 标识头：一眼看出这条流走的是哪条路（redirect / cache / relay）
    assert resp.headers["x-tonicuisc-stream"] == "redirect"


def test_stream_skips_redirect_when_cdn_has_no_https(app_env, monkeypatch) -> None:
    """CDN 不支持 https：跳过去浏览器照样放不了，老实中转（同源，能放）。"""
    from pathlib import Path

    service = app_env["service"]
    fake = _FakeUpstream(200, b"abc", {"content-length": "3"})

    def fake_open(item_id: str, *, range_header: str | None = None):
        return fake, Path("x.mp3"), Path("x.mp3.tmp")

    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {"url": "http://cdn.test/x.mp3", "headers": {}, "ext": "mp3"},
    )
    monkeypatch.setattr(media, "_host_supports_https", lambda url: False)
    monkeypatch.setattr(service, "open_upstream", fake_open)
    monkeypatch.setattr(service, "relay", lambda response, target, temp: iter([b"abc"]))

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:1",
        headers={"X-API-Key": key, "X-Forwarded-Proto": "https"},
    )
    assert resp.status_code == 200, resp.text
    assert resp.content == b"abc"


def test_stream_relays_when_direct_url_needs_headers(app_env, monkeypatch) -> None:
    """直链要带 Referer 之类：浏览器给媒体请求加不了自定义头，
    跳过去只会 403，这种情况必须退回中转（边拉边写缓存）。"""
    from pathlib import Path

    service = app_env["service"]
    fake = _FakeUpstream(200, b"abc", {"content-length": "3"})

    def fake_open(item_id: str, *, range_header: str | None = None):
        return fake, Path("x.mp3"), Path("x.mp3.tmp")

    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {
            "url": "https://cdn.test/x.mp3",
            "headers": {"Referer": "https://kuwo.cn"},
            "ext": "mp3",
        },
    )
    monkeypatch.setattr(service, "open_upstream", fake_open)
    monkeypatch.setattr(service, "relay", lambda response, target, temp: iter([b"abc"]))

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get("/api/stream/kw:1", headers={"X-API-Key": key})
    assert resp.status_code == 200, resp.text
    assert resp.headers["x-tonicuisc-stream"] == "relay"
    assert resp.content == b"abc"


def test_stream_redirects_when_direct_url_only_wants_browser_headers(app_env, monkeypatch) -> None:
    """直链只要 UA / Accept 这类「浏览器本来就会带」的头：照样 302。

    以前只要 ``headers`` 非空就退中转——而 musicdl 给酷我塞的就是一个 UA，
    等于所有歌都在吃那 3M 出口。浏览器会用自己的 UA 去拿，不需要服务端代劳。
    """
    service = app_env["service"]
    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {
            "url": "https://cdn.test/x.mp3",
            "headers": {"user-agent": "musicdl/1.0", "accept": "*/*"},
            "ext": "mp3",
        },
    )

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:1", headers={"X-API-Key": key}, follow_redirects=False
    )
    assert resp.status_code == 302, resp.text
    assert resp.headers["location"] == "https://cdn.test/x.mp3"


def test_stream_redirect_does_not_probe_the_link(app_env, monkeypatch) -> None:
    """302 那条路不探直链（``check=False``）：探测失败 ≠ 用户浏览器连不上。

    音源 CDN 常按 IP 拦机器，服务器探不动、手机却能放；探一次还要多等最多 6 秒。
    """
    service = app_env["service"]
    seen: dict = {}

    def fake_direct(item_id: str, *, check: bool = True) -> dict:
        seen["check"] = check
        return {"url": "https://cdn.test/x.mp3", "headers": {}, "ext": "mp3"}

    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(service, "direct_url", fake_direct)

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:1", headers={"X-API-Key": key}, follow_redirects=False
    )
    assert resp.status_code == 302, resp.text
    assert seen["check"] is False


def test_stream_relay_param_skips_redirect(app_env, monkeypatch, tmp_path) -> None:
    """``?relay=1``：网页直连 CDN 失败后的兜底，别再 302 回同一个坏链接。"""
    from pathlib import Path

    service = app_env["service"]
    blob = tmp_path / "relay.flac"
    blob.write_bytes(b"0123456789")
    monkeypatch.setattr(service, "cached_file", lambda item_id: Path(blob))
    monkeypatch.setattr(
        service,
        "direct_url",
        lambda item_id, check=True: {"url": "https://cdn.test/x.mp3", "headers": {}, "ext": "mp3"},
    )

    _login_via_web()
    key = _status()["api_key"]
    resp = client.get(
        "/api/stream/kw:1?relay=1", headers={"X-API-Key": key}, follow_redirects=False
    )
    assert resp.status_code == 200, resp.text
    assert resp.headers["x-tonicuisc-stream"] == "cache"
    assert resp.content == b"0123456789"


def test_stream_first_request_is_still_cached(app_env, monkeypatch) -> None:
    """``bytes=0-``（播放器的第一个请求）照旧整段拉取 + 写缓存，不能变成 206。"""
    from pathlib import Path

    service = app_env["service"]
    seen: dict = {}
    fake = _FakeUpstream(200, b"abc", {"content-length": "3"})

    def fake_open(item_id: str, *, range_header: str | None = None):
        seen["range"] = range_header
        return fake, Path("song.mp3"), Path("song.mp3.part")

    monkeypatch.setattr(service, "cached_file", lambda item_id: None)
    monkeypatch.setattr(service, "open_upstream", fake_open)
    monkeypatch.setattr(service, "relay", lambda response, target, temp: iter([b"abc"]))

    _login_via_web()
    headers = {"X-API-Key": _status()["api_key"], "Range": "bytes=0-"}
    resp = client.get("/api/stream/kw:2", headers=headers)

    assert resp.status_code == 200
    assert seen["range"] is None, "整段请求不该带 Range 给音源"
    # 关键：整段流也要声明「可跳」，否则浏览器认定不可跳，拖进度条只能从头重来
    assert resp.headers["accept-ranges"] == "bytes"
    assert resp.headers["content-length"] == "3"


def test_open_upstream_passes_range_to_source(app_env, monkeypatch) -> None:
    """``open_upstream(range_header=...)`` 要把 Range 透给音源，否则 CDN 只会从头发。"""
    from pathlib import Path
    from types import SimpleNamespace

    service = app_env["service"]
    seen: dict = {}

    def fake_open(song, url, *, extra_headers=None, **_kwargs):
        seen["extra"] = extra_headers
        return _FakeUpstream(206, b"", {"content-range": "bytes 10-19/100"})

    monkeypatch.setattr(service, "_open_url", fake_open)
    monkeypatch.setattr(
        service,
        "get_song",
        lambda item_id: SimpleNamespace(
            download_url="http://example.com/a.mp3",
            source="kuwo",
            default_download_headers={},
        ),
    )
    monkeypatch.setattr(service, "cache_path", lambda song: Path("song.mp3"))

    service.open_upstream("kw:1", range_header="bytes=10-")
    assert seen["extra"] == {"Range": "bytes=10-"}

    service.open_upstream("kw:1")  # 整段请求不带 Range
    assert seen["extra"] is None
