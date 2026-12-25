"""安全加固、性能优化与托管二进制自动更新器的单元测试。"""

from __future__ import annotations

import hashlib
import zipfile
from pathlib import Path
from types import SimpleNamespace

import pytest

from tonicuisc_server.core import binaries, download
from tonicuisc_server.services.updates import UpdateService
from tonicuisc_server.storage.redis_runtime import RedisRuntime
from tonicuisc_server.web.sessions import SessionStore


def test_session_store_evicts_anonymous_first_when_full():
    store = SessionStore(ttl=3600, max_sessions=3)
    authed = store.create()
    authed.api_key = "k-authed"
    anon1 = store.create()
    anon2 = store.create()
    assert len(store) == 3

    anon3 = store.create()
    assert len(store) == 3
    # 已登录会话被保留，最早的匿名会话被淘汰
    assert store.get(authed.id) is not None
    assert store.get(anon1.id) is None
    assert store.get(anon2.id) is not None
    assert store.get(anon3.id) is not None


def test_redis_build_config_hardened(tmp_path: Path):
    settings = SimpleNamespace(
        redis_url="",
        redis_password="",
        redis_host="127.0.0.1",
        redis_port=6379,
        redis_db=0,
        redis_data_dir=tmp_path,
        redis_bin_dir=tmp_path / "bin",
        redis_appendonly=True,
        redis_autostart=True,
        redis_download=False,
        redis_server="",
    )
    runtime = RedisRuntime(settings=settings)
    pw = runtime._ensure_managed_password()
    assert len(pw) >= 32
    assert (tmp_path / "redis.pass").read_text(encoding="ascii").strip() == pw

    conf = runtime.build_config()
    assert "bind 127.0.0.1" in conf
    assert "protected-mode yes" in conf
    assert 'dir "."' in conf
    assert 'rename-command EVAL ""' in conf
    assert 'rename-command EVALSHA ""' in conf
    assert f'requirepass "{pw}"' in conf


def test_sha256_verification_and_parse_checksums(tmp_path: Path):
    f = tmp_path / "sample.bin"
    f.write_bytes(b"tonicuisc-binary-payload")
    digest = hashlib.sha256(b"tonicuisc-binary-payload").hexdigest()

    assert download.sha256_file(f) == digest
    download.verify_sha256(f, digest, label="test")
    download.verify_sha256(f, f"sha256:{digest}", label="test")

    with pytest.raises(RuntimeError, match="SHA-256 校验失败"):
        download.verify_sha256(f, "0" * 64, label="test")

    table = download.parse_checksums(f"{digest}  caddy_2.11.2_windows_amd64.zip\n")
    assert table["caddy_2.11.2_windows_amd64.zip"] == digest


def test_atomic_replace_binary(tmp_path: Path):
    target = tmp_path / "tool.exe"
    target.write_bytes(b"old")
    staged = tmp_path / "tool.new"
    staged.write_bytes(b"new-version")

    download.atomic_replace_binary(staged, target)
    assert target.read_bytes() == b"new-version"
    assert not staged.exists()


def test_binaries_update_caddy_with_sha256(tmp_path: Path, monkeypatch):
    # 造一个模拟 zip，里面放一个假 caddy.exe
    zip_path = tmp_path / "remote_caddy.zip"
    with zipfile.ZipFile(zip_path, "w") as zf:
        zf.writestr("caddy.exe" if binaries._is_windows() else "caddy", b"fake-caddy-v2.11.2")
    expected_sha = download.sha256_file(zip_path)

    target_dir = tmp_path / "install"
    target_exe = target_dir / ("caddy.exe" if binaries._is_windows() else "caddy")
    target_dir.mkdir(parents=True, exist_ok=True)
    target_exe.write_bytes(b"old-caddy-v2.10.0")

    monkeypatch.setattr(binaries, "_target_path", lambda name: target_exe)
    monkeypatch.setattr(binaries, "_find_installed", lambda name: target_exe)

    def fake_installed_version(name: str, path: Path | None = None) -> str:
        if path and path.read_bytes() == b"fake-caddy-v2.11.2":
            return "2.11.2"
        return "2.10.0"

    monkeypatch.setattr(binaries, "installed_version", fake_installed_version)
    monkeypatch.setattr(
        binaries,
        "resolve_latest",
        lambda name: ("2.11.2", "https://github.com/caddyserver/caddy/releases/download/v2.11.2/caddy.zip", expected_sha),
    )

    def fake_download_file(url: str, dest: Path, *, label: str = "") -> Path:
        dest.write_bytes(zip_path.read_bytes())
        return dest

    monkeypatch.setattr(binaries, "download_file", fake_download_file)

    result = binaries.update_binary("caddy")
    assert result.updated is True
    assert result.verified_sha256 is True
    assert result.installed_before == "2.10.0"
    assert result.installed_after == "2.11.2"
    assert target_exe.read_bytes() == b"fake-caddy-v2.11.2"


def test_updates_atom_rejects_oversized_xml():
    class BigResp:
        status_code = 200
        text = "<feed>" + ("A" * (1024 * 1024 + 100)) + "</feed>"

        def raise_for_status(self):
            pass

    svc = UpdateService(repo="owner/repo", http_get=lambda *a, **kw: BigResp())
    with pytest.raises(ValueError, match="超过上限"):
        svc._fetch_atom()


def test_get_song_without_refresh_url_skips_network_refresh():
    from tonicuisc_server.services.service import MusicService

    svc = object.__new__(MusicService)
    import threading

    svc._songs = {}
    svc._url_fresh_until = {}
    svc._songs_lock = threading.Lock()

    class FakeStorage:
        def load_song(self, item_id):
            return {"source": "KuwoMusicClient", "identifier": "123", "song_name": "Test", "singers": "Singer"}

        def url_expired(self, item_id):
            return True

    svc.storage = FakeStorage()
    refreshed_calls = []

    def fake_refresh(song):
        refreshed_calls.append(song)
        return SimpleNamespace(source="KuwoMusicClient", identifier="123", song_name="Test", singers="Singer", download_url="https://fresh")

    svc._refresh = fake_refresh

    # 1) refresh_url=False（歌词/本地缓存路径）：不触发 _refresh
    song = svc.get_song("t1234567890abcdef1234", refresh_url=False)
    assert song.song_name == "Test"
    assert refreshed_calls == []

    # 2) 后续需要直链时（refresh_url=True）：按需触发 _refresh
    fresh = svc.get_song("t1234567890abcdef1234", refresh_url=True)
    assert len(refreshed_calls) == 1
    assert getattr(fresh, "download_url", "") == "https://fresh"

