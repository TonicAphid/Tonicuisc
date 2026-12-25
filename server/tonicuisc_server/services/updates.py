"""桌面端更新检查：GitHub Release → 安装包 + gh-proxy 下载地址。

服务端只做「查最新 Release + 选对平台的包 + 拼加速地址」，不代理文件本身。
iOS 明确返回 ``supported: false``（移动端走 App Store / 自签，不做这套）。

GitHub API 匿名只有 60 次/小时，所以结果在进程内缓存 5 分钟；可以用
``TONICUISC_GITHUB_TOKEN`` 提高额度。

**「安装包还没上传完」这个窗口**要特别小心（Release 先建、资产后传，中间可能几分钟）：

* 走 API 时 ``assets`` 是真实列表，缺哪个就是 ``ready: false``；
* 走 Atom 兜底时 Atom **根本不带 assets**，只能按约定文件名拼地址。这时候不能
  想当然认为文件已经存在——否则「刚建好 Release」的窗口里客户端会拿到一个 404
  的安装包地址。所以合成出来的资产要做一次存在性探测（结果缓存 60 秒）；
* 反过来，``ready: false`` 也不能一直被缓存：客户端重试时允许最多 60 秒后就
  重新问一次 GitHub，上传一完成立刻就能更新。
"""

from __future__ import annotations

import html
import re
import threading
import time
import xml.etree.ElementTree as ET
from typing import Any

import requests
from requests.adapters import HTTPAdapter

from ..core.config import SETTINGS
from ..core.download import download_candidates
from ..core.logging import timing_log

_HTTP_TIMEOUT = 10.0
_MAX_ATOM_BYTES = 1024 * 1024  # 1 MB 上限，防止异常/恶意 Atom XML 占用过多内存
_HTTP_SESSION = requests.Session()
_HTTP_ADAPTER = HTTPAdapter(pool_connections=8, pool_maxsize=16)
_HTTP_SESSION.mount("https://", _HTTP_ADAPTER)
_HTTP_SESSION.mount("http://", _HTTP_ADAPTER)
_CACHE_TTL = 5 * 60
#: 「还没上传完」时允许多久就问一次 GitHub（秒）：传完了要能马上看见
_READY_RETRY_AFTER = 60.0
#: 资产存在性探测的结果缓存多久（秒）。**给得短**：上传完成的瞬间就该变 ready。
_PRESENCE_TTL = 60.0

#: 每个平台优先找的安装包文件名（按顺序回退，兼顾新版统一命名与历史文件名）
_WINDOWS_X64_ASSETS = (
    "tonicuisc-windows-x64-setup.exe",
    "tonicuisc-windows-x64-portable.exe",
    "tonicuisc-windows-x64-portable.zip",
)
_WINDOWS_ARM64_ASSETS = (
    "tonicuisc-windows-arm64-setup.exe",
    "tonicuisc-windows-arm64-portable.exe",
)
_LINUX_ASSETS = ("tonicuisc-linux-x64.tar.gz",)
_MACOS_COMMON_ASSETS = ("tonicuisc-macos-universal.dmg",)
_MACOS_LEGACY_ASSETS = (
    "tonicuisc-macos-arm64.dmg",
    "tonicuisc-macos-x64.dmg",
)
_ALL_ASSETS = (
    _WINDOWS_X64_ASSETS
    + _WINDOWS_ARM64_ASSETS
    + _LINUX_ASSETS
    + _MACOS_COMMON_ASSETS
    + _MACOS_LEGACY_ASSETS
)

#: 探测资产是否存在时用的 UA
_PROBE_UA = "tonicuisc-update/1.0"

_VERSION_RE = re.compile(r"v?(\d+)\.(\d+)\.(\d+)(?:[\s._-]*fix)?", re.IGNORECASE)


def _version_key(label: str | None) -> tuple[int, int, int, int] | None:
    match = _VERSION_RE.search(label or "")
    if not match:
        return None
    fix = 1 if re.search(r"fix", label or "", re.IGNORECASE) else 0
    return int(match.group(1)), int(match.group(2)), int(match.group(3)), fix


def _display_version(tag: str) -> str:
    match = _VERSION_RE.search(tag or "")
    if not match:
        return (tag or "").lstrip("v")
    fix = "fix" if re.search(r"fix", tag or "", re.IGNORECASE) else ""
    return f"{match.group(1)}.{match.group(2)}.{match.group(3)}{fix}"


def _strip_html(text: str) -> str:
    """Atom 的 content 是 HTML；转成纯文本给 App 显示。"""
    plain = html.unescape(text or "")
    plain = re.sub(r"<[^>]+>", "\n", plain)
    plain = re.sub(r"\n[ \t]+", "\n", plain)
    return re.sub(r"\n{3,}", "\n\n", plain).strip()


def _asset_names(platform: str, arch: str | None) -> tuple[str, ...]:
    normalized_arch = (arch or "").strip().lower()
    if platform == "windows":
        if normalized_arch in {"arm64", "aarch64"}:
            return _WINDOWS_ARM64_ASSETS
        return _WINDOWS_X64_ASSETS
    if platform == "linux":
        return _LINUX_ASSETS
    if platform == "macos":
        if normalized_arch in {"x64", "x86_64", "intel"}:
            return ("tonicuisc-macos-universal.dmg", "tonicuisc-macos-x64.dmg")
        return ("tonicuisc-macos-universal.dmg", "tonicuisc-macos-arm64.dmg")
    return ()


class UpdateService:
    def __init__(
        self,
        *,
        repo: str | None = None,
        token: str | None = None,
        ttl: int = _CACHE_TTL,
        http_get: Any = None,
    ) -> None:
        self.repo = (repo or SETTINGS.github_repo).strip().strip("/")
        self.token = (token if token is not None else SETTINGS.github_token).strip()
        self.ttl = ttl
        self._http_get = http_get or _HTTP_SESSION.get
        #: 保护「缓存」本身：只在读写内存时短暂持有，**绝不跨网络请求**。
        self._lock = threading.Lock()
        #: 单飞：同一时刻只让一个线程去问 GitHub，其余线程等它的结果。
        self._fetch_lock = threading.Lock()
        self._cached_at = 0.0
        self._cached: dict[str, Any] | None = None
        #: 合成资产（Atom 兜底）的存在性探测结果：url -> (存在?, 记录时间)
        self._presence: dict[str, tuple[bool, float]] = {}

    # ------------------------------------------------------------------ 对外
    def check(
        self,
        platform: str,
        arch: str | None = None,
        version: str | None = None,
        build: str | None = None,
    ) -> dict[str, Any]:
        platform = (platform or "").strip().lower()
        if platform in {"ios", "android"}:
            return {
                "supported": False,
                "platform": platform,
                "message": "移动端不通过服务端检查更新",
            }
        if platform not in {"windows", "macos", "linux"}:
            raise ValueError(f"不支持的平台：{platform}")

        release = self.latest_release()
        if release is None:
            return {
                "supported": True,
                "platform": platform,
                "arch": arch or "",
                "ready": False,
                "latest": None,
                "has_update": False,
                "message": "还没有发布版本",
            }

        tag = str(release.get("tag_name") or "")
        latest = _display_version(tag)
        current_key = _version_key(version)
        latest_key = _version_key(latest)
        has_update = bool(latest_key and (current_key is None or latest_key > current_key))

        chosen = self._pick_asset(release, platform, arch)
        if chosen is None and release.get("_cache_fresh", 0) > _READY_RETRY_AFTER:
            # 缓存里没有这个平台的包，而缓存已经放了一会儿：可能用户正赶上「上传中」。
            # 允许重新问一次 GitHub（带 ``max_age`` 的软过期），上传一完成就能 ready。
            fresher = self.latest_release(max_age=_READY_RETRY_AFTER)
            if fresher is not None:
                release = fresher
                tag = str(release.get("tag_name") or "")
                latest = _display_version(tag)
                latest_key = _version_key(latest)
                has_update = bool(latest_key and (current_key is None or latest_key > current_key))
                chosen = self._pick_asset(release, platform, arch)

        payload: dict[str, Any] = {
            "supported": True,
            "platform": platform,
            "arch": arch or "",
            "current": version or "",
            "build": build or "",
            "latest": latest,
            "has_update": has_update,
            "published_at": release.get("published_at") or "",
            "notes": str(release.get("body") or "")[:8000],
            "html_url": release.get("html_url") or "",
            "ready": chosen is not None,
            "asset": None,
        }
        if chosen is None:
            payload["message"] = "新版本已发布，但对应平台的安装包还没上传完，稍后再试"
            return payload

        direct_url = str(chosen.get("browser_download_url") or "")
        if release.get("_synthetic_assets") and not self._asset_exists(direct_url):
            # Atom 兜底拼出来的文件名：文件到底传没传上来得亲眼看一眼。
            # 不看就返回 ready 的话，客户端会去下一个 404 的安装包。
            payload["ready"] = False
            payload["message"] = "新版本已发布，但对应平台的安装包还没上传完，稍后再试"
            return payload

        payload["asset"] = {
            "name": str(chosen.get("name") or ""),
            "size": int(chosen.get("size") or 0),
            "url": download_candidates(direct_url)[0],
            "direct_url": direct_url,
            "digest": str(chosen.get("digest") or ""),
        }
        return payload

    @staticmethod
    def _pick_asset(release: dict[str, Any], platform: str, arch: str | None) -> dict[str, Any] | None:
        """按平台与架构挑一个安装包。"""
        assets = {
            str(asset.get("name")): asset
            for asset in (release.get("assets") or [])
            if isinstance(asset, dict) and asset.get("name")
        }
        return next((assets[name] for name in _asset_names(platform, arch) if name in assets), None)

    def _asset_exists(self, url: str) -> bool:
        """探测安装包在不在（只给 Atom 兜底拼出来的地址用，结果缓存 60 秒）。

        用 ``Range: bytes=0-0`` 的 GET 而不是 HEAD：老版本 GitHub 企业版 / 某些
        加速镜像对 HEAD 支持不一致，GET 一个字节最稳。只关心「不是 4xx」。
        """
        if not url:
            return False
        now = time.time()
        cached = self._presence.get(url)
        if cached is not None and now - cached[1] < _PRESENCE_TTL:
            return cached[0]
        exists = False
        try:
            response = self._http_get(
                url,
                headers={"User-Agent": _PROBE_UA, "Range": "bytes=0-0", "Accept": "*/*"},
                timeout=_HTTP_TIMEOUT,
                stream=True,
            )
            try:
                exists = int(getattr(response, "status_code", 500)) < 400
            finally:
                closer = getattr(response, "close", None)
                if callable(closer):
                    closer()
        except Exception as exc:
            timing_log(f"[update] 探测安装包失败（当作还没传完）: {type(exc).__name__}: {exc}")
            exists = False
        if len(self._presence) > 64:
            self._presence.clear()
        self._presence[url] = (exists, now)
        return exists

    def latest_release(self, *, max_age: float | None = None) -> dict[str, Any] | None:
        """查最新正式 Release（默认带 5 分钟进程内缓存）。

        GitHub API 匿名额度只有 60 次/小时，超了会 403；这时退回 releases.atom
        （不耗 API 额度），再不行就返回上一次的缓存，避免客户端只看到 502。

        **网络请求绝不在锁里做**：以前整段 ``_fetch_latest`` 都被 ``self._lock``
        包着，GitHub 一慢（或挨个试镜像），所有 ``/api/update``、``/download/xxx``
        调用者就排成一队干等。现在锁只护内存读写，网络那段用 ``_fetch_lock``
        做单飞：别人拉的时候你等它的结果，不用重复打 GitHub。
        """
        ttl = self.ttl if max_age is None else min(self.ttl, float(max_age))
        cached, cached_at = self._snapshot()
        if cached is not None and time.time() - cached_at < ttl:
            return cached
        with self._fetch_lock:
            cached, cached_at = self._snapshot()
            if cached is not None and time.time() - cached_at < ttl:
                return cached  # 等锁的这段时间里，别人已经拉回来了
            try:
                data = self._fetch_latest()
            except Exception as exc:
                if cached is not None:
                    timing_log(f"[update] 刷新失败，继续用旧缓存: {type(exc).__name__}: {exc}")
                    return cached
                raise
            with self._lock:
                self._cached = data
                self._cached_at = time.time()
            return data

    def _snapshot(self) -> tuple[dict[str, Any] | None, float]:
        """取缓存 + 它的年龄（秒），顺便写进数据里给 ``check()`` 判断要不要重试。"""
        with self._lock:
            cached, at = self._cached, self._cached_at
        if cached is None:
            return None, 0.0
        snapshot = dict(cached)
        snapshot["_cache_fresh"] = max(time.time() - at, 0.0)
        return snapshot, at

    def clear_cache(self) -> None:
        with self._lock:
            self._cached = None
            self._cached_at = 0.0
            self._presence.clear()

    # ------------------------------------------------------------------ 内部
    def _fetch_latest(self) -> dict[str, Any] | None:
        try:
            return self._fetch_api()
        except Exception as exc:
            # 403（rate limit）/ 网络失败都走 Atom；Atom 是 GitHub 的公开 feed，
            # 不消耗 API 额度，够拿 tag / 说明 / 发布时间。
            timing_log(f"[update] GitHub API 失败，改用 releases.atom: {type(exc).__name__}: {exc}")
            return self._fetch_atom()

    def _fetch_api(self) -> dict[str, Any] | None:
        headers = {
            "Accept": "application/vnd.github+json",
            "User-Agent": "tonicuisc-update/1.0",
        }
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}"
        url = f"https://api.github.com/repos/{self.repo}/releases/latest"
        started = time.perf_counter()
        response = self._http_get(url, headers=headers, timeout=_HTTP_TIMEOUT)
        try:
            response.raise_for_status()
        except requests.HTTPError:
            if getattr(response, "status_code", None) == 404:
                return None
            raise
        data = response.json()
        timing_log(f"[update] GitHub latest {self.repo}: {data.get('tag_name')} ({time.perf_counter() - started:.2f}s)")
        return data if isinstance(data, dict) else None

    def _fetch_atom(self) -> dict[str, Any] | None:
        url = f"https://github.com/{self.repo}/releases.atom"
        # 直连 GitHub 在部分网络会超时；Atom 也走一遍 gh-proxy 镜像再兜底直连。
        targets = download_candidates(url)
        last_error: Exception | None = None
        for target in targets:
            try:
                response = self._http_get(
                    target,
                    headers={"User-Agent": "tonicuisc-update/1.0", "Accept": "application/atom+xml"},
                    timeout=_HTTP_TIMEOUT,
                )
                response.raise_for_status()
                text = response.text
                if len(text.encode("utf-8", "ignore")) > _MAX_ATOM_BYTES:
                    raise ValueError("Atom feed 体积超过上限")
                if "<feed" not in text:
                    raise ValueError("返回内容不是 Atom feed")
                root = ET.fromstring(text)
                break
            except Exception as exc:  # 换下一个镜像
                last_error = exc
                continue
        else:
            raise last_error or RuntimeError("获取 releases.atom 失败")

        ns = {"a": "http://www.w3.org/2005/Atom"}
        entry = root.find("a:entry", ns)
        if entry is None:
            return None
        tag = (entry.findtext("a:title", default="", namespaces=ns) or "").strip()
        if not tag:
            return None
        link = entry.find("a:link[@rel='alternate']", ns)
        if link is None:
            link = entry.find("a:link", ns)
        href = str(link.get("href") or "") if link is not None else ""
        content = entry.findtext("a:content", default="", namespaces=ns) or ""
        updated = (entry.findtext("a:updated", default="", namespaces=ns) or "").strip()
        timing_log(f"[update] GitHub atom {self.repo}: {tag}")
        return {
            "tag_name": tag,
            "body": _strip_html(content),
            "published_at": updated,
            "html_url": href,
            # Atom 不列 assets，按约定文件名直接拼下载地址；三个平台的文件名是固定的。
            # ``_synthetic_assets``：这些条目**不是** GitHub 说的，文件到底传没传上来
            # 未知，``check()`` 必须自己探一下才能说 ready。
            "_synthetic_assets": True,
            "assets": [
                {
                    "name": name,
                    "size": 0,
                    "browser_download_url": f"https://github.com/{self.repo}/releases/download/{tag}/{name}",
                    "digest": "",
                }
                for name in _ALL_ASSETS
            ],
        }


_service: UpdateService | None = None
_service_lock = threading.Lock()


def get_update_service() -> UpdateService:
    global _service
    with _service_lock:
        if _service is None:
            _service = UpdateService()
        return _service
