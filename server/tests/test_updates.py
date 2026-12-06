"""桌面更新检查：Release 资产选择、代理 URL、版本比较与缓存。全部离线。"""

from __future__ import annotations

import pytest
import requests

from tonicuisc_server.services.updates import UpdateService


class _Response:
    def __init__(self, payload: dict, status: int = 200, text: str = "") -> None:
        self._payload = payload
        self.status_code = status
        self.text = text

    def raise_for_status(self) -> None:
        if self.status_code >= 400:
            raise requests.HTTPError(response=self)  # type: ignore[arg-type]

    def json(self) -> dict:
        return self._payload


def _release(tag: str = "v0.2.5", assets: dict[str, str] | None = None) -> dict:
    assets = assets if assets is not None else {
        "tonicuisc-windows-x64-setup.exe": "https://github.com/o/r/releases/download/v0.2.5/x64-setup.exe",
        "tonicuisc-windows-x64-portable.exe": "https://github.com/o/r/releases/download/v0.2.5/x64-portable.exe",
        "tonicuisc-windows-arm64-setup.exe": "https://github.com/o/r/releases/download/v0.2.5/arm64-setup.exe",
        "tonicuisc-windows-arm64-portable.exe": "https://github.com/o/r/releases/download/v0.2.5/arm64-portable.exe",
        "tonicuisc-linux-x64.tar.gz": "https://github.com/o/r/releases/download/v0.2.5/linux.tar.gz",
        "tonicuisc-macos-universal.dmg": "https://github.com/o/r/releases/download/v0.2.5/universal.dmg",
    }
    return {
        "tag_name": tag,
        "body": "修复若干问题",
        "published_at": "2026-10-24T01:00:00Z",
        "html_url": f"https://github.com/o/r/releases/tag/{tag}",
        "assets": [
            {"name": name, "size": 123, "browser_download_url": url, "digest": "sha256:abc"}
            for name, url in assets.items()
        ],
    }


def _service(release: dict, calls: list[int] | None = None) -> UpdateService:
    calls = calls if calls is not None else []

    def fake_get(url, **kwargs):
        calls.append(1)
        return _Response(release)

    return UpdateService(repo="o/r", token="", ttl=600, http_get=fake_get)


def test_windows_prefers_installer_and_uses_gh_proxy() -> None:
    service = _service(_release())

    result = service.check("windows", version="v0.2.4", build="12")

    assert result["ready"] is True
    assert result["has_update"] is True
    assert result["latest"] == "0.2.5"
    assert result["asset"]["name"] == "tonicuisc-windows-x64-setup.exe"
    assert result["asset"]["url"].startswith("https://gh-proxy.com/https://github.com/")
    assert result["asset"]["direct_url"].startswith("https://github.com/")


def test_windows_arm64_and_portable_fallbacks() -> None:
    service = _service(_release())
    arm_setup = service.check("windows", arch="arm64", version="0.2.4")
    assert arm_setup["asset"]["name"] == "tonicuisc-windows-arm64-setup.exe"

    portable_only = _service(
        _release(
            assets={
                "tonicuisc-windows-x64-portable.exe": "https://github.com/o/r/x64-portable.exe",
                "tonicuisc-windows-x64-portable.zip": "https://github.com/o/r/x64-portable.zip",
                "tonicuisc-windows-arm64-portable.exe": "https://github.com/o/r/arm64-portable.exe",
            }
        )
    )
    assert portable_only.check("windows", arch="x64")["asset"]["name"] == "tonicuisc-windows-x64-portable.exe"
    assert portable_only.check("windows", arch="aarch64")["asset"]["name"] == "tonicuisc-windows-arm64-portable.exe"

    legacy_zip = _service(_release(assets={"tonicuisc-windows-x64-portable.zip": "https://github.com/o/r/x64-portable.zip"}))
    assert legacy_zip.check("windows")["asset"]["name"] == "tonicuisc-windows-x64-portable.zip"


def test_macos_prefers_universal_dmg_and_keeps_legacy_fallback() -> None:
    service = _service(_release())

    arm = service.check("macos", arch="arm64", version="0.2.5")
    intel = service.check("macos", arch="x64", version="0.2.5")

    assert arm["asset"]["name"] == "tonicuisc-macos-universal.dmg"
    assert intel["asset"]["name"] == "tonicuisc-macos-universal.dmg"
    assert arm["has_update"] is False

    legacy = _service(
        _release(
            assets={
                "tonicuisc-macos-arm64.dmg": "https://github.com/o/r/arm64.dmg",
                "tonicuisc-macos-x64.dmg": "https://github.com/o/r/x64.dmg",
            }
        )
    )
    assert legacy.check("macos", arch="arm64")["asset"]["name"] == "tonicuisc-macos-arm64.dmg"
    assert legacy.check("macos", arch="x64")["asset"]["name"] == "tonicuisc-macos-x64.dmg"


def test_missing_asset_is_not_ready() -> None:
    service = _service(_release(assets={"tonicuisc-windows-x64-setup.exe": "https://github.com/o/r/setup.exe"}))

    result = service.check("macos", arch="arm64", version="v0.2.4")

    assert result["ready"] is False
    assert result["asset"] is None
    assert "还没上传完" in result["message"]


def test_ios_is_unsupported() -> None:
    result = UpdateService(repo="o/r", http_get=lambda *a, **k: None).check("ios")
    assert result["supported"] is False


def test_version_comparison_and_fix_suffix() -> None:
    service = _service(_release("v0.2.5fix"))

    newer = service.check("linux", version="v0.2.5")
    same = service.check("linux", version="v0.2.5fix")

    assert newer["has_update"] is True
    assert same["has_update"] is False
    assert newer["latest"] == "0.2.5fix"


def test_release_is_cached() -> None:
    calls: list[int] = []
    service = _service(_release(), calls)

    service.check("windows", version="0.2.4")
    service.check("linux", version="0.2.4")

    assert len(calls) == 1


def test_no_release_returns_not_ready() -> None:
    service = UpdateService(repo="o/r", http_get=lambda *a, **k: _Response({}, status=404))

    result = service.check("windows", version="0.2.4")

    assert result["ready"] is False
    assert result["latest"] is None


def test_api_rate_limit_falls_back_to_atom() -> None:
    atom = """<?xml version="1.0" encoding="utf-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom">
      <entry>
        <title>v0.2.6</title>
        <link rel="alternate" href="https://github.com/o/r/releases/tag/v0.2.6"/>
        <updated>2026-10-24T02:12:46Z</updated>
        <content type="html">&lt;p&gt;修复更新检查&lt;/p&gt;</content>
      </entry>
    </feed>"""

    def fake_get(url, **kwargs):
        if "api.github.com" in url:
            return _Response({}, status=403)
        return _Response({}, text=atom)

    service = UpdateService(repo="o/r", token="", ttl=600, http_get=fake_get)
    result = service.check("windows", version="v0.2.5")

    assert result["latest"] == "0.2.6"
    assert result["has_update"] is True
    assert result["ready"] is True
    assert result["asset"]["name"] == "tonicuisc-windows-x64-setup.exe"
    assert result["asset"]["url"].startswith("https://gh-proxy.com/https://github.com/o/r/releases/download/v0.2.6/")
    assert "修复更新检查" in result["notes"]


def test_unknown_platform_raises() -> None:
    service = _service(_release())
    with pytest.raises(ValueError):
        service.check("plan9")


_ATOM = """<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <title>v0.2.6</title>
    <link rel="alternate" href="https://github.com/o/r/releases/tag/v0.2.6"/>
    <updated>2026-10-24T02:12:46Z</updated>
    <content type="html">&lt;p&gt;修复更新检查&lt;/p&gt;</content>
  </entry>
</feed>"""


def _atom_service(asset_status: int):
    """Atom 兜底 + 安装包探测结果可控（``asset_status``）。"""
    probes: list[str] = []

    def fake_get(url, **kwargs):
        if "api.github.com" in url:
            return _Response({}, status=403)
        if "/releases/download/" in url:
            probes.append(url)
            return _Response({}, status=asset_status)
        return _Response({}, text=_ATOM)

    return UpdateService(repo="o/r", token="", ttl=600, http_get=fake_get), probes


def test_atom_fallback_does_not_pretend_asset_is_uploaded() -> None:
    """Atom 里没有 assets 列表，文件名是**拼**出来的——没传上来就不能说 ready。

    以前这里不看文件存不存在，直接 ready: true，客户端会去下一个 404 的安装包
    （正好撞上「Release 已建、资产还在上传」那个窗口）。
    """
    service, probes = _atom_service(asset_status=404)

    result = service.check("windows", version="v0.2.5")

    assert probes, "必须真的探一下安装包在不在"
    assert result["ready"] is False
    assert result["asset"] is None
    assert "还没上传完" in result["message"]


def test_atom_fallback_becomes_ready_after_upload() -> None:
    """探测通过（文件已在）就是正常的 ready: true。"""
    service, probes = _atom_service(asset_status=200)

    result = service.check("windows", version="v0.2.5")

    assert probes
    assert result["ready"] is True
    assert result["asset"]["name"] == "tonicuisc-windows-x64-setup.exe"


def test_ready_becomes_true_without_waiting_for_full_cache_ttl() -> None:
    """「还没上传完」不能一直缓存着：重试时应该能重新问 GitHub（最多 60 秒一次）。

    上传完成的瞬间，用户刷新就该看到 ready——而不是等到 5 分钟缓存过期。
    """
    uploaded = {"done": False}

    def fake_get(url, **kwargs):
        if "api.github.com" in url:
            assets = {}
            if uploaded["done"]:
                assets["tonicuisc-windows-x64-setup.exe"] = "https://github.com/o/r/setup.exe"
            return _Response(_release(assets=assets))
        return _Response({}, text=_ATOM)

    service = UpdateService(repo="o/r", token="", ttl=600, http_get=fake_get)
    assert service.check("windows", version="v0.2.4")["ready"] is False

    # 把缓存「变旧」一点点（超过 _READY_RETRY_AFTER）再问一次
    service._cached_at -= 120
    uploaded["done"] = True

    again = service.check("windows", version="v0.2.4")
    assert again["ready"] is True
    assert again["asset"]["name"] == "tonicuisc-windows-x64-setup.exe"
