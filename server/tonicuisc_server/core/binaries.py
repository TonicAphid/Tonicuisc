"""托管二进制组件（Redis / Caddy / lego）自动检查更新与原地替换。

设计要点：

1. **自动拿最新版**：从官方 GitHub Releases API 拉取最新正式版本（``caddyserver/caddy``、
   ``go-acme/lego``、Windows ``redis-windows/redis-windows``、Linux ``redis/redis``）。
2. **SHA-256 完整性校验**：大文件走 ``gh-proxy`` 镜像加速下载，但 SHA-256 优先取自
   GitHub 官方 API 的 ``digest`` 字段或直连官方 ``checksums.txt``；不匹配立刻丢弃，
   防止第三方镜像投毒。
3. **原子替换**：先解压到临时目录并试跑 ``--version`` 确认可执行，再用
   :func:`~tonicuisc_server.core.download.atomic_replace_binary` 替换旧文件（兼容 Windows
   正在运行中的 ``.exe``，替换前也会停掉由本进程托管的 Redis）。
"""

from __future__ import annotations

import os
import platform
import re
import shutil
import subprocess
import tarfile
import tempfile
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .config import SETTINGS
from .download import (
    atomic_replace_binary,
    download_candidates,
    download_file,
    fetch_github_latest,
    fetch_text,
    parse_checksums,
    verify_sha256,
)

SUPPORTED_BINARIES = ("redis", "caddy", "lego")

_REPOS = {
    "caddy": "caddyserver/caddy",
    "lego": "go-acme/lego",
    "redis_win": "redis-windows/redis-windows",
    "redis_linux": "redis/redis",
}

#: GitHub API 不可达时的安全兜底版本（已修复 CVE-2026-30851/30852 与 CVE-2025-49844）
FALLBACK_CADDY_VERSION = "2.11.2"
FALLBACK_LEGO_VERSION = "5.5.2"
FALLBACK_REDIS_LINUX_VERSION = "7.2.11"

_VERSION_RE = re.compile(r"v?(\d+)\.(\d+)(?:\.(\d+))?(?:\.(\d+))?")


@dataclass
class BinaryStatus:
    name: str
    path: Path | None
    installed: str
    latest: str
    needs_update: bool
    asset_url: str = ""
    sha256: str = ""
    error: str = ""


@dataclass
class UpdateResult:
    name: str
    updated: bool
    installed_before: str
    installed_after: str
    path: Path | None = None
    verified_sha256: bool = False
    message: str = ""


def _log(name: str, message: str) -> None:
    print(f"[bins:{name}] {message}", flush=True)


def _is_windows() -> bool:
    return os.name == "nt"


def _arch() -> str:
    machine = platform.machine().lower()
    if machine in {"arm64", "aarch64"}:
        return "arm64"
    return "amd64"


def _version_tuple(text: str) -> tuple[int, ...] | None:
    match = _VERSION_RE.search(text or "")
    if not match:
        return None
    parts = [int(g) for g in match.groups() if g is not None]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts)


def _version_string(text: str) -> str:
    match = _VERSION_RE.search(text or "")
    if not match:
        return (text or "").strip().lstrip("v")
    parts = [g for g in match.groups() if g is not None]
    return ".".join(parts)


def _target_path(name: str) -> Path:
    sub = "win" if _is_windows() else "linux"
    if name == "redis":
        exe = "redis-server.exe" if _is_windows() else "redis-server"
        return SETTINGS.redis_bin_dir / exe
    if name == "caddy":
        exe = "caddy.exe" if _is_windows() else "caddy"
        return SETTINGS.caddy_dir / sub / exe
    if name == "lego":
        exe = "lego.exe" if _is_windows() else "lego"
        return SETTINGS.caddy_dir / sub / exe
    raise ValueError(f"未知组件：{name}")


def _find_installed(name: str) -> Path | None:
    target = _target_path(name)
    if target.is_file():
        return target
    if name == "redis":
        from ..storage.redis_runtime import RUNTIME

        return RUNTIME.find_server()
    if name == "caddy":
        from . import caddy

        return caddy.find_caddy(auto_download=False)
    if name == "lego":
        from . import acme

        return acme.find_lego(auto_download=False)
    return None


def installed_version(name: str, path: Path | None = None) -> str:
    """探测本地二进制版本号；未安装或探测失败返回空串。"""
    exe = path or _find_installed(name)
    if exe is None or not exe.is_file():
        return ""
    args = [str(exe), "version"] if name == "caddy" else [str(exe), "--version"]
    try:
        result = subprocess.run(
            args,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=15,
            creationflags=subprocess.CREATE_NO_WINDOW if _is_windows() else 0,
        )
    except (OSError, subprocess.SubprocessError):
        return ""
    output = (result.stdout or result.stderr or "").strip()
    if not output:
        return ""
    return _version_string(output.splitlines()[0])


def _asset_digest(asset: dict[str, Any]) -> str:
    digest = str(asset.get("digest") or "").strip()
    if digest.lower().startswith("sha256:") and len(digest) == 71:
        return digest[7:].lower()
    return ""


def _resolve_checksum_from_release(release: dict[str, Any], asset: dict[str, Any]) -> str:
    """优先取 GitHub API 原生 ``digest``，否则从 Release 附带的 checksums.txt 解析。"""
    direct = _asset_digest(asset)
    if direct:
        return direct
    asset_name = str(asset.get("name") or "")
    assets = release.get("assets") or []
    for candidate in assets:
        if not isinstance(candidate, dict):
            continue
        cname = str(candidate.get("name") or "")
        lower = cname.lower()
        if "checksum" in lower or lower.endswith(".sha256") or lower.endswith(".sha256sum"):
            url = str(candidate.get("browser_download_url") or "")
            if not url:
                continue
            try:
                text = fetch_text(url, prefer_direct=True)
            except Exception:
                continue
            table = parse_checksums(text)
            if asset_name in table:
                return table[asset_name]
            # 某些单文件 .sha256 只写了一行 64 位哈希
            stripped = text.strip().split()[0] if text.strip() else ""
            if len(stripped) == 64 and all(c in "0123456789abcdefABCDEF" for c in stripped):
                if cname.startswith(asset_name):
                    return stripped.lower()
    return ""


def _pick_caddy_asset(release: dict[str, Any]) -> tuple[str, str, str]:
    tag = str(release.get("tag_name") or "").strip()
    ver = _version_string(tag)
    arch = _arch()
    os_part = "windows" if _is_windows() else "linux"
    ext = ".zip" if _is_windows() else ".tar.gz"
    wanted = f"caddy_{ver}_{os_part}_{arch}{ext}"
    for asset in release.get("assets") or []:
        if isinstance(asset, dict) and str(asset.get("name") or "") == wanted:
            url = str(asset.get("browser_download_url") or "")
            return ver, url, _resolve_checksum_from_release(release, asset)
    raise RuntimeError(f"Caddy {tag} 未找到适配资产 {wanted}")


def _pick_lego_asset(release: dict[str, Any]) -> tuple[str, str, str]:
    tag = str(release.get("tag_name") or "").strip()
    ver = _version_string(tag)
    arch = _arch()
    os_part = "windows" if _is_windows() else "linux"
    ext = ".zip" if _is_windows() else ".tar.gz"
    wanted = f"lego_v{ver}_{os_part}_{arch}{ext}"
    for asset in release.get("assets") or []:
        if isinstance(asset, dict) and str(asset.get("name") or "") == wanted:
            url = str(asset.get("browser_download_url") or "")
            return ver, url, _resolve_checksum_from_release(release, asset)
    raise RuntimeError(f"lego {tag} 未找到适配资产 {wanted}")


def _pick_redis_asset(release: dict[str, Any]) -> tuple[str, str, str]:
    tag = str(release.get("tag_name") or "").strip()
    ver = _version_string(tag)
    if _is_windows():
        arch_token = "arm64" if _arch() == "arm64" else "x64"
        candidates: list[dict[str, Any]] = []
        for asset in release.get("assets") or []:
            if not isinstance(asset, dict):
                continue
            name = str(asset.get("name") or "")
            lower = name.lower()
            if not lower.endswith(".zip"):
                continue
            if "windows" in lower and arch_token in lower:
                candidates.append(asset)
        if not candidates:
            raise RuntimeError(f"redis-windows {tag} 未找到 Windows {arch_token} zip")
        # 优先不带 With-Service 的精简包（直接用 redis-server.exe + dll），其次 msys2/cygwin
        candidates.sort(
            key=lambda a: (
                "with-service" in str(a.get("name") or "").lower(),
                "msys2" not in str(a.get("name") or "").lower(),
                len(str(a.get("name") or "")),
            )
        )
        chosen = candidates[0]
        url = str(chosen.get("browser_download_url") or "")
        return ver, url, _resolve_checksum_from_release(release, chosen)

    # Linux：优先走 GitHub tag 源码包（可自动走 v4.gh-proxy.org 等加速镜像），download.redis.io 仅作最后兜底
    git_tag = tag or ver
    url = f"https://github.com/redis/redis/archive/refs/tags/{git_tag}.tar.gz"
    return ver, url, ""


def resolve_latest(name: str) -> tuple[str, str, str]:
    """返回 ``(latest_version, download_url, expected_sha256)``。"""
    if name == "caddy":
        release = fetch_github_latest(_REPOS["caddy"])
        return _pick_caddy_asset(release)
    if name == "lego":
        release = fetch_github_latest(_REPOS["lego"])
        return _pick_lego_asset(release)
    if name == "redis":
        repo = _REPOS["redis_win"] if _is_windows() else _REPOS["redis_linux"]
        release = fetch_github_latest(repo)
        return _pick_redis_asset(release)
    raise ValueError(f"未知组件：{name}")


def check_binary(name: str) -> BinaryStatus:
    """对比单个组件的本地版本与官方最新版本。"""
    path = _find_installed(name)
    current = installed_version(name, path)
    try:
        latest, url, sha256 = resolve_latest(name)
    except Exception as exc:
        return BinaryStatus(
            name=name,
            path=path,
            installed=current,
            latest="",
            needs_update=False,
            error=f"{type(exc).__name__}: {exc}",
        )
    cur_t = _version_tuple(current)
    lat_t = _version_tuple(latest)
    needs = path is None or cur_t is None or (lat_t is not None and lat_t > cur_t)
    return BinaryStatus(
        name=name,
        path=path,
        installed=current,
        latest=latest,
        needs_update=needs,
        asset_url=url,
        sha256=sha256,
    )


def check_all(names: list[str] | tuple[str, ...] | None = None) -> list[BinaryStatus]:
    targets = list(names) if names else list(SUPPORTED_BINARIES)
    return [check_binary(name) for name in targets]


def _safe_tar_extract(tar: tarfile.TarFile, dest: Path) -> None:
    try:
        tar.extractall(dest, filter="data")
    except TypeError:
        tar.extractall(dest)


def _download_verified(url: str, dest: Path, expected_sha256: str, *, label: str) -> bool:
    """按镜像优先顺序下载；若提供了 SHA-256 则强制校验，校验失败自动换下一个源。"""
    candidates = download_candidates(url) if "github.com" in url else [url]
    if "github.com/redis/redis/archive/refs/tags/" in url:
        ver = _version_string(url.rsplit("/", 1)[-1].removesuffix(".tar.gz"))
        if ver:
            candidates.append(f"https://download.redis.io/releases/redis-{ver}.tar.gz")
    errors: list[str] = []
    for index, candidate in enumerate(candidates, start=1):
        host = candidate.split("/")[2] if "//" in candidate else candidate
        _log(label, f"[{index}/{len(candidates)}] 下载自 {host}")
        try:
            download_file(candidate, dest, label=label)
            if expected_sha256:
                verify_sha256(dest, expected_sha256, label=label)
                _log(label, f"SHA-256 校验通过（{expected_sha256[:16]}…）")
                return True
            return False
        except Exception as exc:
            errors.append(f"{host}: {type(exc).__name__}: {exc}")
            _log(label, f"  源 {host} 失败：{exc}")
            dest.unlink(missing_ok=True)
    raise RuntimeError(f"{label} 下载/校验全部失败：\n  " + "\n  ".join(errors))


def _extract_single_binary(archive: Path, binary_name: str, dest_file: Path) -> None:
    if archive.suffix.lower() == ".zip":
        with zipfile.ZipFile(archive) as bundle:
            member = next(
                (info for info in bundle.infolist() if not info.is_dir() and Path(info.filename).name.lower() == binary_name.lower()),
                None,
            )
            if member is None:
                raise RuntimeError(f"{archive.name} 里没有 {binary_name}")
            with bundle.open(member) as src, dest_file.open("wb") as dst:
                shutil.copyfileobj(src, dst)
        return

    with tarfile.open(archive, "r:*") as bundle:
        member = next(
            (item for item in bundle.getmembers() if item.isfile() and Path(item.name).name == binary_name),
            None,
        )
        if member is None:
            raise RuntimeError(f"{archive.name} 里没有 {binary_name}")
        extracted = bundle.extractfile(member)
        if extracted is None:
            raise RuntimeError(f"无法读取 {archive.name} 里的 {binary_name}")
        with extracted, dest_file.open("wb") as dst:
            shutil.copyfileobj(extracted, dst)
    if not _is_windows():
        dest_file.chmod(0o755)


def _install_redis_windows(archive: Path, bin_dir: Path) -> Path:
    """从 Windows Redis zip 解出 redis-server.exe / redis-cli.exe 及伴随的 *.dll，原子替换。"""
    bin_dir.mkdir(parents=True, exist_ok=True)
    keep = {"redis-server.exe", "redis-cli.exe"}
    staged_dir = Path(tempfile.mkdtemp(prefix="redis-stage-", dir=str(bin_dir)))
    try:
        staged_files: list[Path] = []
        with zipfile.ZipFile(archive) as bundle:
            for info in bundle.infolist():
                if info.is_dir():
                    continue
                base = Path(info.filename).name
                lower = base.lower()
                if lower not in keep and not lower.endswith(".dll"):
                    continue
                dest = staged_dir / base
                with bundle.open(info) as src, dest.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
                staged_files.append(dest)

        staged_server = staged_dir / "redis-server.exe"
        if not staged_server.is_file():
            raise RuntimeError(f"{archive.name} 里没有 redis-server.exe")

        # 先验证新二进制可执行，再替换现有文件
        probe = installed_version("redis", staged_server)
        if not probe:
            raise RuntimeError("新下载的 redis-server.exe 无法正常执行 --version")

        # 替换前先停掉本进程拉起的旧 Redis，避免文件占用
        from ..storage.redis_runtime import RUNTIME

        if RUNTIME.started_by_us:
            RUNTIME.stop()

        for file in staged_files:
            atomic_replace_binary(file, bin_dir / file.name)
        return bin_dir / "redis-server.exe"
    finally:
        shutil.rmtree(staged_dir, ignore_errors=True)


def _install_redis_linux(archive: Path, bin_dir: Path) -> Path:
    """Linux：解出官方源码并编译出 redis-server，验证后原子替换。"""
    for tool in ("make", "gcc"):
        if shutil.which(tool) is None:
            raise RuntimeError(f"系统缺少 {tool}，无法编译最新版 Redis（可用 apt 升级系统 redis-server）")
    bin_dir.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="redis-build-", dir=str(bin_dir)))
    try:
        with tarfile.open(archive, "r:*") as tar:
            _safe_tar_extract(tar, work)
        source_dir = next((p for p in work.iterdir() if p.is_dir() and p.name.startswith("redis-")), None)
        if source_dir is None:
            raise RuntimeError("源码包目录未找到")
        jobs = str(os.cpu_count() or 2)
        _log("redis", f"正在编译 Redis（make -j{jobs}）...")
        res = subprocess.run(["make", f"-j{jobs}"], cwd=str(source_dir), capture_output=True, text=True, check=False)
        if res.returncode != 0:
            tail = (res.stderr or res.stdout or "").strip().splitlines()
            raise RuntimeError(f"make 失败：{tail[-1] if tail else res.returncode}")
        built = source_dir / "src" / "redis-server"
        if not built.is_file():
            raise RuntimeError("编译完成但未找到 src/redis-server")
        from ..storage.redis_runtime import RUNTIME

        if RUNTIME.started_by_us:
            RUNTIME.stop()
        target = bin_dir / "redis-server"
        atomic_replace_binary(built, target)
        return target
    finally:
        shutil.rmtree(work, ignore_errors=True)


def update_binary(name: str, *, force: bool = False) -> UpdateResult:
    """检查并自动更新指定托管二进制至官方最新版本，原子替换现有文件。"""
    if name not in SUPPORTED_BINARIES:
        raise ValueError(f"不支持的组件：{name}（可选：{', '.join(SUPPORTED_BINARIES)}）")

    status = check_binary(name)
    if status.error:
        return UpdateResult(
            name=name,
            updated=False,
            installed_before=status.installed,
            installed_after=status.installed,
            path=status.path,
            message=f"获取最新版本失败：{status.error}",
        )

    target = _target_path(name)
    if not force and not status.needs_update:
        return UpdateResult(
            name=name,
            updated=False,
            installed_before=status.installed,
            installed_after=status.installed,
            path=status.path or target,
            message=f"已是最新版本（{status.installed}）",
        )

    _log(
        name,
        f"准备更新：{status.installed or '未安装'} -> {status.latest}",
    )
    target.parent.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix=f"{name}-update-", dir=str(target.parent)))
    try:
        suffix = ".zip" if status.asset_url.lower().endswith(".zip") else ".tar.gz"
        archive = work / f"{name}-{status.latest}{suffix}"
        verified = _download_verified(status.asset_url, archive, status.sha256, label=name)

        if name == "redis":
            if _is_windows():
                final_path = _install_redis_windows(archive, target.parent)
            else:
                final_path = _install_redis_linux(archive, target.parent)
        else:
            staged = work / target.name
            _extract_single_binary(archive, target.name, staged)
            probe = installed_version(name, staged)
            if not probe:
                raise RuntimeError(f"新下载的 {target.name} 无法正常执行")
            atomic_replace_binary(staged, target)
            final_path = target

        after = installed_version(name, final_path) or status.latest
        _log(name, f"更新完成：{final_path}（{after}）")
        return UpdateResult(
            name=name,
            updated=True,
            installed_before=status.installed,
            installed_after=after,
            path=final_path,
            verified_sha256=verified,
            message=f"已更新：{status.installed or '未安装'} -> {after}"
            + ("（SHA-256 已校验）" if verified else ""),
        )
    finally:
        shutil.rmtree(work, ignore_errors=True)


def update_all(names: list[str] | tuple[str, ...] | None = None, *, force: bool = False) -> list[UpdateResult]:
    targets = list(names) if names else list(SUPPORTED_BINARIES)
    results: list[UpdateResult] = []
    for name in targets:
        try:
            results.append(update_binary(name, force=force))
        except Exception as exc:
            current = installed_version(name)
            results.append(
                UpdateResult(
                    name=name,
                    updated=False,
                    installed_before=current,
                    installed_after=current,
                    path=_find_installed(name),
                    message=f"更新失败：{exc}",
                )
            )
    return results


__all__ = [
    "BinaryStatus",
    "FALLBACK_CADDY_VERSION",
    "FALLBACK_LEGO_VERSION",
    "FALLBACK_REDIS_LINUX_VERSION",
    "SUPPORTED_BINARIES",
    "UpdateResult",
    "check_all",
    "check_binary",
    "installed_version",
    "resolve_latest",
    "update_all",
    "update_binary",
]
