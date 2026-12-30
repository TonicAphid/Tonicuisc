"""从 GitHub Releases 下载二进制的公共部分（Caddy 和 lego 共用）。

国内直连 GitHub Releases 经常很慢或直接失败，所以**优先走加速镜像**。
镜像逻辑只写这一份：:mod:`tonicuisc_server.core.caddy` 和
:mod:`tonicuisc_server.core.lego` 都从这里拿，避免两处漂移。

``TONICUISC_GH_PROXY`` 可以覆盖镜像：

* 没设 —— 用内置的几个镜像 + 最后直连兜底；
* 设成 ``https://xxx/`` —— 只用这个镜像 + 直连兜底；
* 设成空串 —— 只直连（机器本身能上 GitHub 时最快）。
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

#: 单个文件的下载超时（秒）
DOWNLOAD_TIMEOUT = 180.0
#: 元数据 / 校验文件拉取超时（秒）
META_TIMEOUT = 20.0
#: 下载缓冲块
DOWNLOAD_CHUNK = 256 * 1024

#: GitHub 加速镜像（前缀式：把原始 URL 整个接在后面；优先 v4.gh-proxy.org）
DEFAULT_GH_PROXIES = (
    "https://v4.gh-proxy.org/",
    "https://gh-proxy.com/",
    "https://ghfast.top/",
    "https://ghproxy.net/",
)

_SHA256_LINE_RE = re.compile(r"^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$")


def download_candidates(url: str) -> list[str]:
    """给一个 GitHub 原始 URL，返回按优先级排好的下载地址列表（直连永远在最后）。"""
    configured = os.getenv("TONICUISC_GH_PROXY")
    if configured is None:
        proxies = list(DEFAULT_GH_PROXIES)
    else:
        configured = configured.strip()
        proxies = [configured] if configured else []

    candidates: list[str] = []
    for prefix in proxies:
        candidates.append(prefix.rstrip("/") + "/" + url)
    candidates.append(url)  # 直连兜底
    return candidates


def sha256_file(path: Path) -> str:
    """计算本地文件的 SHA-256 十六进制摘要（小写）。"""
    digest = hashlib.sha256()
    with path.open("rb") as fp:
        while True:
            chunk = fp.read(DOWNLOAD_CHUNK)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest().lower()


def verify_sha256(path: Path, expected: str, *, label: str = "") -> None:
    """校验下载文件的 SHA-256，不匹配直接抛 RuntimeError。"""
    want = expected.strip().lower()
    if want.startswith("sha256:"):
        want = want[7:].strip()
    if len(want) != 64:
        raise RuntimeError(f"{label or path.name} 的期望 SHA-256 格式无效：{expected!r}")
    actual = sha256_file(path)
    if actual != want:
        raise RuntimeError(
            f"{label or path.name} SHA-256 校验失败（可能镜像被篡改或文件损坏）："
            f"期望 {want[:16]}…，实际 {actual[:16]}…"
        )


def parse_checksums(text: str) -> dict[str, str]:
    """解析标准 ``<sha256>  <filename>`` 校验文件内容，返回 ``{basename: sha256}``。"""
    out: dict[str, str] = {}
    for line in (text or "").splitlines():
        match = _SHA256_LINE_RE.match(line.strip())
        if not match:
            continue
        digest, name = match.group(1).lower(), Path(match.group(2).strip()).name
        if name:
            out[name] = digest
    return out


def fetch_github_latest(repo: str, *, token: str = "", timeout: float = META_TIMEOUT) -> dict[str, Any]:
    """从 GitHub 官方 API 拉取仓库最新正式 Release 元数据（不经第三方镜像）。"""
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "tonicuisc-updater/1.0",
    }
    tok = (token or os.getenv("TONICUISC_GITHUB_TOKEN") or "").strip()
    if tok:
        headers["Authorization"] = f"Bearer {tok}"
    url = f"https://api.github.com/repos/{repo.strip('/')}/releases/latest"
    request = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        raw = response.read(2 * 1024 * 1024)
    data = json.loads(raw.decode("utf-8"))
    if not isinstance(data, dict):
        raise RuntimeError(f"GitHub API 返回格式异常：{repo}")
    return data


def fetch_text(url: str, *, prefer_direct: bool = True, timeout: float = META_TIMEOUT) -> str:
    """下载小型文本文件（如 checksums.txt）。默认优先直连官方源以防镜像篡改校验和。"""
    urls = [url] + [u for u in download_candidates(url) if u != url] if prefer_direct else download_candidates(url)
    last_error: Exception | None = None
    for candidate in urls:
        try:
            request = urllib.request.Request(candidate, headers={"User-Agent": "tonicuisc-fetch/1.0"})
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return response.read(1024 * 1024).decode("utf-8", errors="replace")
        except Exception as exc:
            last_error = exc
            continue
    raise last_error or RuntimeError(f"获取 {url} 失败")


def atomic_replace_binary(staged: Path, target: Path) -> None:
    """原子替换二进制文件（兼容 Windows 正在运行的 .exe 占用）。"""
    target.parent.mkdir(parents=True, exist_ok=True)
    if os.name != "nt":
        try:
            staged.chmod(0o755)
        except OSError:
            pass
        os.replace(staged, target)
        return

    # 清理上次替换留下的 .old
    backup = target.with_name(target.name + ".old")
    try:
        backup.unlink(missing_ok=True)
    except OSError:
        pass
    try:
        os.replace(staged, target)
    except OSError:
        # Windows 上运行中的 .exe 允许重命名但不允许直接覆盖：先挪走旧文件再换入新文件
        if target.exists():
            os.replace(target, backup)
        os.replace(staged, target)


def download_file(url: str, dest: Path, *, label: str = "") -> Path:
    """下载到临时文件、成功后原子改名；失败不留半个文件。

    ``label`` 只用于日志前缀（``[caddy]`` / ``[lego]``）。
    """
    prefix = f"[{label}] " if label else ""

    def say(message: str) -> None:
        print(f"{prefix}{message}", flush=True)

    dest.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(url, headers={"User-Agent": "tonicuisc-fetch/1.0"})
    fd, temp_name = tempfile.mkstemp(prefix=f"{dest.name}.", suffix=".part", dir=str(dest.parent))
    temp_path = Path(temp_name)
    written = 0
    try:
        with os.fdopen(fd, "wb") as out, urllib.request.urlopen(request, timeout=DOWNLOAD_TIMEOUT) as response:
            while True:
                chunk = response.read(DOWNLOAD_CHUNK)
                if not chunk:
                    break
                out.write(chunk)
                written += len(chunk)
        os.replace(temp_path, dest)
    except BaseException:
        try:
            temp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise
    say(f"下载完成 {dest.name}（{written / 1048576:.1f} MB）")
    return dest


__all__ = [
    "DEFAULT_GH_PROXIES",
    "DOWNLOAD_CHUNK",
    "DOWNLOAD_TIMEOUT",
    "META_TIMEOUT",
    "atomic_replace_binary",
    "download_candidates",
    "download_file",
    "fetch_github_latest",
    "fetch_text",
    "parse_checksums",
    "sha256_file",
    "verify_sha256",
]
