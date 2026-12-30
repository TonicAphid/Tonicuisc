"""下载、缓存与「边下边播」。

musicdl 每次搜索都会新建 ``<时间戳> <关键词>`` 目录，所以下载完要把文件
挪到稳定的缓存路径（``files_dir``），缓存才能跨搜索命中。
"""

from __future__ import annotations

import re
import shutil
import threading
import time
import uuid
from collections.abc import Iterable, Iterator
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import TYPE_CHECKING, Any

import requests
from requests.adapters import HTTPAdapter

_FALLBACK_SESSION = requests.Session()
_FALLBACK_ADAPTER = HTTPAdapter(pool_connections=8, pool_maxsize=16)
_FALLBACK_SESSION.mount("https://", _FALLBACK_ADAPTER)
_FALLBACK_SESSION.mount("http://", _FALLBACK_ADAPTER)

from ..core.config import SETTINGS
from ..core.constants import AUDIO_SUFFIXES, SEARCH_RESIDUE_MAX_AGE, USER_AGENT
from ..core.errors import DownloadFailed, SongNotFound
from ..core.logging import download_log, timing_log
from ..core.mime import is_playable_ext, is_valid_audio_bytes, is_valid_audio_file, is_valid_audio_header
from ..core.song_ids import legacy_parts, public_song_id, resolve_song_id
from ..core.text import clean
from ..core.locks import bounded_lock
from .kuwo_fast import fetch_kuwo_lyric

if TYPE_CHECKING:
    from ..storage import Storage

#: 两次「按容量清缓存」之间至少隔多久（秒）
FILE_PRUNE_INTERVAL = 300.0


_LEGACY_FILE_RE = re.compile(r"^([A-Za-z0-9]+MusicClient)_(.+)$")


def migrate_legacy_files(files_dir: Path, storage_ids: Iterable[str] = ()) -> int:
    """把缓存目录里残存的 ``<Source>_<identifier>.*`` 批量改名成 ``t<20hex>.*``。

    先用 ``songs`` 表里的精确 ``Source:identifier`` 建映射（应对源内编号含特殊字符），
    再兜底识别 ``*MusicClient_<id>`` 文件名（歌已被裁出表也能改对）。
    目标已存在且非空时直接删重复老文件；被占用的文件跳过。
    """
    if not files_dir.exists():
        return 0
    stem_map: dict[str, str] = {}
    for sid in storage_ids:
        parts = legacy_parts(sid)
        if parts is None:
            continue
        source, identifier = parts
        old_stem = re.sub(r'[\\/:*?"<>|]', "_", f"{source}_{identifier}")
        new_stem = public_song_id(source, identifier)
        if old_stem != new_stem:
            stem_map[old_stem] = new_stem

    moved = 0
    for path in list(files_dir.iterdir()):
        try:
            if not path.is_file() or path.suffix.lower() == ".part":
                continue
        except OSError:
            continue
        new_stem = stem_map.get(path.stem)
        if new_stem is None:
            match = _LEGACY_FILE_RE.match(path.stem)
            if match is None:
                continue
            new_stem = public_song_id(match.group(1), match.group(2))
        target = files_dir / f"{new_stem}{path.suffix.lower()}"
        if target == path:
            continue
        try:
            if target.exists() and target.stat().st_size > 0:
                path.unlink()
                moved += 1
                continue
            if path.stat().st_size <= 0:
                path.unlink()
                continue
            path.replace(target)
            moved += 1
        except OSError:
            continue
    return moved


def _megabytes(value: float) -> str:
    """字节（或字节/秒）→ 保留一位小数的 MB。"""
    return f"{value / (1024 * 1024):.1f}"


class DownloadMixin:
    """宿主需要提供：``files_dir``、``work_dir``、``_download_locks``、``_locks_guard``、
    ``_relay_lock`` / ``_relay_inflight`` / ``_enter_relay()`` / ``_exit_relay()``、
    ``_cache_playback_pool``，以及 ``get_song()`` / ``_refresh()`` / ``client``。"""

    if TYPE_CHECKING:
        files_dir: Path
        work_dir: Path
        storage: Storage

    # ------------------------------------------------------------------ 路径
    def _lock_for(self, item_id: str) -> threading.Lock:
        return bounded_lock(self._download_locks, self._locks_guard, resolve_song_id(item_id))

    def migrate_cache_files(self) -> int:
        """把 ``files_dir`` 里的老缓存文件名（含 ``.lrc``）一次性收拢到哈希命名。"""
        return migrate_legacy_files(self.files_dir, self.storage.song_storage_ids())

    def cache_path(self, song: Any) -> Path:
        """稳定的缓存文件名：对外哈希 id + 后缀。

        对外 id 已经是哈希，缓存文件也按它命名，就不再跟着 musicdl 的内部
        音源名 / 源内编号漂移。``ext`` 是音源给的元数据，必须洗成纯后缀：
        ``../../x`` 这种能把文件写出 ``files_dir`` 之外（写文件和读歌词都会跟着越界）。
        """
        raw_ext = clean(getattr(song, "ext", "") or "").lstrip(".")
        ext = re.sub(r"[^A-Za-z0-9]", "", raw_ext).lower()[:8] or "mp3"
        stem = public_song_id(getattr(song, "source", ""), getattr(song, "identifier", ""))
        return self.files_dir / f"{stem}.{ext}"

    def _legacy_cache_path(self, song: Any) -> Path:
        """哈希改造前的缓存文件名，只用于懒迁移老文件。"""
        raw_ext = clean(getattr(song, "ext", "") or "").lstrip(".")
        ext = re.sub(r"[^A-Za-z0-9]", "", raw_ext).lower()[:8] or "mp3"
        source = getattr(song, "source", "") or ""
        identifier = getattr(song, "identifier", "") or ""
        stem = re.sub(r'[\\/:*?"<>|]', "_", f"{source}_{identifier}")
        return self.files_dir / f"{stem}.{ext}"

    def _migrate_legacy(self, song: Any, target: Path) -> Path | None:
        """新路径没有、老路径有整首歌时顺手搬过来；返回可用的文件路径。

        不批量迁移：缓存目录里可能有几千个文件，一次性改名既慢又会在中途失败时
        留下半新半旧的状态。读取时顺路搬，几次播放之后自然收敛。
        """
        try:
            if target.exists() and target.stat().st_size > 0:
                return target
        except OSError:
            pass
        legacy = self._legacy_cache_path(song)
        if legacy == target or not legacy.exists():
            return None
        try:
            if legacy.stat().st_size <= 0:
                return None
            return self._promote(legacy, target)
        except (OSError, DownloadFailed):
            return None

    def _legacy_path(self, song: Any) -> Path | None:
        """musicdl 自己算出来的保存路径（没有就返回 None）。"""
        try:
            raw = song.save_path
        except Exception:
            return None
        if not raw or not str(raw).strip():
            return None
        return Path(str(raw))

    def _promote(self, source_path: Path, target: Path) -> Path:
        """把 musicdl 下载的文件挪到稳定缓存路径，并清掉那次的时间戳目录。"""
        if target.suffix.lower() not in AUDIO_SUFFIXES or not is_valid_audio_bytes(source_path):
            try:
                source_path.unlink(missing_ok=True)
            except OSError:
                pass
            raise DownloadFailed(f"音频格式不受支持或文件已加密，拒绝写入缓存: {target.name}")
        target.parent.mkdir(parents=True, exist_ok=True)
        try:
            if source_path.resolve() == target.resolve():
                return target
        except OSError:
            pass
        try:
            shutil.move(str(source_path), str(target))
        except OSError:
            try:
                shutil.copyfile(source_path, target)
            except OSError as exc:
                # move 和 copy 都失败：抛个能被上层翻译成 502 的错，
                # 而不是让原始 OSError 冒泡成 500
                raise DownloadFailed(f"缓存文件搬运失败: {exc}") from exc
        lyric_source, lyric_target = source_path.with_suffix(".lrc"), target.with_suffix(".lrc")
        if lyric_source.exists() and not lyric_target.exists():
            try:
                shutil.move(str(lyric_source), str(lyric_target))
            except OSError:
                pass
        self._prune(source_path.parent)
        return target

    def _prune(self, directory: Path) -> None:
        """清理下载残留：只删 *.pkl 之类的记录文件，音频一律不动。

        多首歌可能落在同一个时间戳目录里，所以只有目录真的空了才删目录。
        """
        work_dir = self.work_dir.resolve()
        current = directory
        while True:
            try:
                current = current.resolve()
            except OSError:
                return
            if current == work_dir or work_dir not in current.parents:
                return
            try:
                for leftover in current.iterdir():
                    if leftover.is_file() and leftover.suffix.lower() not in AUDIO_SUFFIXES:
                        leftover.unlink(missing_ok=True)
                current.rmdir()
            except OSError:
                return
            current = current.parent

    def _prune_search_dirs(self) -> None:
        """清掉 musicdl 每次搜索留下的 "<时间戳> 关键词" 空壳目录（只剩 *.pkl）。"""
        self._prune_partial_files()
        self._prune_files_if_due()
        if not self.work_dir.exists():
            return
        now = time.time()
        for source_dir in self.work_dir.iterdir():
            if not source_dir.is_dir():
                continue
            for run_dir in source_dir.iterdir():
                if not run_dir.is_dir():
                    continue
                try:
                    if now - run_dir.stat().st_mtime < SEARCH_RESIDUE_MAX_AGE:
                        continue
                    files = [p for p in run_dir.iterdir() if p.is_file()]
                except OSError:
                    continue
                if any(p.suffix.lower() in AUDIO_SUFFIXES for p in files):
                    continue
                for leftover in files:
                    leftover.unlink(missing_ok=True)
                try:
                    run_dir.rmdir()
                except OSError:
                    pass

    def _prune_partial_files(self, max_age: float = 600.0) -> None:
        """清掉边下边播留下的半截 ``*.part``（临时文件是按请求随机命名的）。

        正在写的那些一定很新，所以闲置超过 ``max_age`` 秒才删。
        """
        if not self.files_dir.exists():
            return
        now = time.time()
        for partial in self.files_dir.glob("*.part"):
            try:
                if now - partial.stat().st_mtime >= max_age:
                    partial.unlink(missing_ok=True)
            except OSError:
                continue

    def _prune_files_if_due(self) -> None:
        """按容量清缓存，但最多每 5 分钟跑一次（每次搜索都全量 stat 太亏）。"""
        now = time.time()
        due = now - float(getattr(self, "_last_file_prune", 0.0)) >= FILE_PRUNE_INTERVAL
        if not due:
            return
        self._last_file_prune = now
        try:
            removed = self.prune_files()
        except Exception as exc:  # 清缓存失败不能影响搜索
            timing_log(f"清理音频缓存失败（忽略）: {exc}")
            return
        if removed:
            timing_log(f"音频缓存超过上限，淘汰了 {removed} 个文件")

    def prune_files(self, max_bytes: int | None = None) -> int:
        """缓存目录超过容量上限时，按「最久没被用过」（mtime）淘汰。

        以前这里完全没有上限：一首 20~30MB，几千首就是几十上百 GB，小机器磁盘
        写满之后下载和边下边播都会失败（而且是在已经吐出 200 之后才炸，客户端
        只看到 truncated）。正在播放的文件删不掉（Windows 上被占用会 OSError），
        就跳过，下次再说。

        返回删掉的文件数。
        """
        if not self.files_dir.exists():
            return 0
        limit = SETTINGS.cache_max_bytes if max_bytes is None else int(max_bytes)
        if limit <= 0:
            return 0
        entries: list[tuple[float, int, Path]] = []
        total = 0
        for path in self.files_dir.iterdir():
            try:
                if not path.is_file() or path.suffix.lower() == ".part":
                    continue
                stat = path.stat()
            except OSError:
                continue
            entries.append((stat.st_mtime, stat.st_size, path))
            total += stat.st_size
        if total <= limit:
            return 0
        entries.sort()
        removed = 0
        for _mtime, size, path in entries:
            if total <= limit:
                break
            try:
                path.unlink()
            except OSError:
                continue  # 正在被读 / 被占用：留着，下次再淘汰
            path.with_suffix(".lrc").unlink(missing_ok=True)
            total -= size
            removed += 1
        return removed

    # ------------------------------------------------------------------ 下载
    def ensure_file(self, item_id: str) -> Path:
        """下载这首歌并返回本地路径（线程安全）。"""
        song = self.get_song(item_id)
        target = self.cache_path(song)
        if target.suffix.lower() not in AUDIO_SUFFIXES:
            raise DownloadFailed(f"不支持的加密或非标准音频格式: {target.suffix}")
        existing = self._migrate_legacy(song, target)
        if existing is not None and is_valid_audio_file(existing):
            return existing
        with self._lock_for(item_id):
            existing = self._migrate_legacy(song, target)
            if existing is not None and is_valid_audio_file(existing):
                return existing
            # 之前 musicdl 直接下到时间戳目录的情况，直接搬过来复用
            legacy = self._legacy_path(song)
            if legacy is not None and legacy.exists() and legacy.stat().st_size > 0:
                return self._promote(legacy, target)

            name = clean(getattr(song, "song_name", "") or "") or item_id
            started = time.perf_counter()
            download_log(f"{name} 开始下载（{item_id}）")
            try:
                path = self._download_once(song, target)
            except Exception as exc:
                download_log(f"{name} 下载失败：{exc}")
                raise
            size = path.stat().st_size if path.exists() else 0
            elapsed = max(time.perf_counter() - started, 0.001)
            download_log(
                f"{name} 下载完成 {_megabytes(size)} MB / {elapsed:.1f}s（{_megabytes(size / elapsed)} MB/s）"
            )
            return path

    def _download_once(self, song: Any, target: Path) -> Path:
        """真正去 musicdl 取文件（``ensure_file`` 负责日志 / 锁 / 缓存命中）。"""
        last_error: Exception | None = None
        for attempt in range(2):
            if not (isinstance(getattr(song, "download_url", None), str) and getattr(song, "download_url", "").startswith("http")):
                refreshed = self._refresh(song)
                if refreshed is not song:
                    song = refreshed
            try:
                # musicdl 的 download() 里写死了 rich 进度条，先换成空实现，
                # 日志统一由 [download] 那几行说明（见 core/logging.py）。
                self.silence_progress()  # type: ignore[attr-defined]  # 宿主（SourceMixin）提供
                downloaded = self.client.download(song_infos=[song]) or []
                last_error = None
            except Exception as exc:  # 网络 / 音源侧失败
                downloaded, last_error = [], exc
            # 找到能用的文件就收工；找不到（含 musicdl **静默返回空列表**）
            # 也走一次「换直链再试」——以前只有抛异常才重试
            for candidate in [*downloaded, song]:
                candidate_path = self._legacy_path(candidate)
                if candidate_path is not None and candidate_path.exists() and candidate_path.stat().st_size > 0:
                    return self._promote(candidate_path, target)
            refreshed = self._refresh(song)  # 直链过期就换一条再试
            if attempt == 0 and refreshed is not song:
                song = refreshed
                continue
            break
        if last_error is not None:
            raise DownloadFailed(str(last_error)) from last_error
        raise DownloadFailed("下载失败：音源未返回可用文件")

    def cached_file(self, item_id: str) -> Path | None:
        """已经下载好的文件就返回路径，否则返回 None（不会再触发下载或直链刷新）。"""
        song = self.get_song(item_id, refresh_url=False)
        target = self.cache_path(song)
        if target.suffix.lower() not in AUDIO_SUFFIXES:
            return None
        existing = self._migrate_legacy(song, target)
        if existing is not None:
            if is_valid_audio_file(existing):
                return existing
            timing_log(f"本地缓存文件头异常（可能为加密/损坏文件），忽略：{existing.name}")
            return None
        # musicdl 自己算出来的老保存路径（时间戳目录里）也照旧收编
        legacy = self._legacy_path(song)
        if legacy is not None and legacy.exists() and legacy.stat().st_size > 0:
            try:
                return self._promote(legacy, target)
            except DownloadFailed:
                return None
        return None

    def cached_info(self, item_id: str) -> tuple[Path, int] | None:
        """缓存里的整首歌 + 字节数；没缓存返回 None，歌曲不认识则抛 ``SongNotFound``。

        给 ``/api/cache`` 用：既要能区分「没缓存」和「这首歌不认识」，
        又**绝不能**因为一次查询去联网下载。
        """
        path = self.cached_file(item_id)
        if path is None:
            return None
        try:
            size = path.stat().st_size
        except OSError:
            return None
        return (path, size) if size > 0 else None

    def cached_info_batch(self, item_ids: list[str]) -> dict[str, Any]:
        """批量查缓存状态（纯本地 + 单次 Redis pipeline，不触发任何网络刷新）。"""
        cached: list[dict[str, Any]] = []
        missing: list[str] = []
        unknown: list[str] = []
        if not item_ids:
            return {"cached": cached, "missing": missing, "unknown": unknown}

        # 1) 一次性扫描缓存目录，避免对 200 首逐个 stat
        disk_files: dict[str, tuple[Path, int]] = {}
        try:
            if self.files_dir.exists():
                for path in self.files_dir.iterdir():
                    try:
                        if not path.is_file() or path.suffix.lower() not in AUDIO_SUFFIXES:
                            continue
                        size = path.stat().st_size
                        if size > 0:
                            disk_files[path.stem] = (path, size)
                    except OSError:
                        continue
        except OSError:
            pass

        # 2) 批量判定「服务端是否认识这首歌」（先查内存，其余用单次 Redis pipeline）
        now = time.time()
        known: dict[str, bool] = {}
        need_redis: list[str] = []
        with self._songs_lock:
            for sid in item_ids:
                public = resolve_song_id(sid)
                entry = self._songs.get(public) or self._songs.get(sid)
                if entry is not None and entry[1] >= now:
                    known[sid] = True
                else:
                    need_redis.append(sid)

        if need_redis:
            storage = self.storage
            client = getattr(storage, "client", None)
            if client is not None and hasattr(storage, "_k"):
                songs_key = storage._k("songs")
                id_map_key = storage._k("song_ids")
                pipe = client.pipeline(transaction=False)
                for sid in need_redis:
                    public = resolve_song_id(sid)
                    pipe.hexists(songs_key, sid)
                    pipe.hexists(songs_key, public)
                    pipe.hexists(id_map_key, public)
                results = pipe.execute()
                for idx, sid in enumerate(need_redis):
                    known[sid] = bool(results[3 * idx] or results[3 * idx + 1] or results[3 * idx + 2])
            else:
                for sid in need_redis:
                    known[sid] = bool(storage.known_song(sid))

        # 3) 归类：已知且本地有有效音频文件 → cached，否则 missing；不认识 → unknown
        for sid in item_ids:
            if not known.get(sid):
                unknown.append(sid)
                continue
            public = resolve_song_id(sid)
            hit = disk_files.get(public)
            if hit is not None:
                path, size = hit
                if is_valid_audio_file(path):
                    cached.append({"id": sid, "bytes": size, "ext": path.suffix.lstrip(".").lower()})
                    continue
            missing.append(sid)

        return {"cached": cached, "missing": missing, "unknown": unknown}

    def cache_stats(self) -> dict[str, Any]:
        """缓存目录现状：整首数量、占用字节、上限。

        全量 stat 一遍目录，和 ``prune_files`` 同量级；只给设置页/诊断用，
        别放进播放热路径。
        """
        count = 0
        total = 0
        try:
            entries = list(self.files_dir.iterdir())
        except OSError:
            entries = []
        for path in entries:
            try:
                if not path.is_file() or path.suffix.lower() == ".part":
                    continue
                size = path.stat().st_size
            except OSError:
                continue
            total += size
            if path.suffix.lower() in AUDIO_SUFFIXES:
                count += 1
        return {
            "count": count,
            "bytes": total,
            "limit_bytes": SETTINGS.cache_max_bytes,
            "dir": str(self.files_dir),
        }

    # ------------------------------------------------------- 边下边播（未缓存时用）
    def open_upstream(self, item_id: str, *, range_header: str | None = None) -> tuple[Any, Path, Path]:
        """连上音源直链，返回 (响应, 缓存目标, 临时文件)。

        先拿到响应头再交给 StreamingResponse，这样上游报错还能正常返回 502。
        请求走 musicdl 自己的会话（UA / cookies / 代理都已就绪），
        直接用裸 requests 会被 CDN 403。
        403/404 多半是直链过期，会自动重搜一次换新链接再试。

        ``range_header`` 是浏览器/播放器要跳转时带来的 ``Range``：透给音源，
        能拿到 206 就直接从中途开始放（见 ``api/routes/media.py``）。
        """
        song = self.get_song(item_id)
        response: Any = None
        last_error: Exception | None = None
        extra = {"Range": range_header} if range_header else None
        for attempt in range(2):
            if not is_playable_ext(getattr(song, "ext", None)):
                refreshed = self._refresh(song)
                if attempt == 0 and refreshed is not song and is_playable_ext(getattr(refreshed, "ext", None)):
                    song = refreshed
                else:
                    raise DownloadFailed(f"不支持的加密或非标准音频格式: .{getattr(song, 'ext', '')}")
            url = getattr(song, "download_url", None)
            if not isinstance(url, str) or not url.startswith("http"):
                refreshed = self._refresh(song)
                if attempt == 0 and refreshed is not song:
                    song = refreshed
                    url = getattr(song, "download_url", None)
                if not isinstance(url, str) or not url.startswith("http"):
                    raise DownloadFailed("该歌曲没有可用下载链接")
            try:
                response = self._open_url(song, url, extra_headers=extra)
                break
            except Exception as exc:
                last_error = exc
                refreshed = self._refresh(song)
                if attempt == 1 or refreshed is song:
                    break
                song = refreshed
        if response is None:
            raise DownloadFailed(str(last_error))
        target = self.cache_path(song)
        self._migrate_legacy(song, target)
        target.parent.mkdir(parents=True, exist_ok=True)
        # 每次拉流用自己的临时文件：两个请求同时边下边播同一个文件时，
        # 共用一个 .part 会把字节交错写坏缓存
        return response, target, target.with_name(f"{target.name}.{uuid.uuid4().hex[:8]}.part")

    def _open_url(
        self,
        song: Any,
        url: str,
        *,
        timeout: tuple[float, float] = (10, 30),
        extra_headers: dict[str, str] | None = None,
    ) -> Any:
        headers = {str(k): str(v) for k, v in dict(getattr(song, "default_download_headers", None) or {}).items()}
        if extra_headers:
            headers.update(extra_headers)
        cookies = dict(getattr(song, "default_download_cookies", None) or {})
        kwargs: dict[str, Any] = {"stream": True, "timeout": timeout}
        if headers:
            kwargs["headers"] = headers
        if cookies:
            kwargs["cookies"] = cookies
        source_client = (getattr(self.client, "music_clients", None) or {}).get(getattr(song, "source", None))
        if source_client is not None and hasattr(source_client, "get"):
            response = source_client.get(url, **kwargs)
        else:  # 兜底：至少带上 UA
            response = _FALLBACK_SESSION.get(url, stream=True, timeout=timeout, headers=headers or {"User-Agent": USER_AGENT})
        response.raise_for_status()
        return response

    def url_alive(self, song: Any, url: str, *, timeout: tuple[float, float] = (4.0, 6.0)) -> str | None:
        """探一下直链现在还能不能用；能用返回 ``None``，否则返回原因。

        为什么要探：``/api/url`` 返回的是**搜索那一刻**缓存下来的 CDN 直链，酷我的
        链接带时效，过一会儿就是 403。客户端拿到这种链接交给播放器，表现是
        「一点声音都没有」——播放器的错误事件在部分后端上会被吞掉（见
        `player_controller.dart` 的看门狗注释），所以必须在服务端先验一次。

        只取前 64 字节（``Range: bytes=0-63``）：顺带校验音频头魔数与总长度，
        拦截已失效/加密的酷我 ``.flac`` 或 6 秒「登录状态已过期」语音提示，迫使上层自动刷新换源。
        """
        if not isinstance(url, str) or not url.startswith("http"):
            return "没有可用直链"
        from .kuwo_fast import _is_spatial_or_dolby_url

        if _is_spatial_or_dolby_url(url):
            return "杜比全景声/空间音效版本，自动切换为标准立体声"
        try:
            response = self._open_url(song, url, timeout=timeout, extra_headers={"Range": "bytes=0-63"})
        except Exception as exc:
            return str(exc) or exc.__class__.__name__
        try:
            status = int(getattr(response, "status_code", 200) or 200)
            headers = getattr(response, "headers", None) or {}
            total_bytes: int | None = None
            if status == 206:
                cr = str(headers.get("Content-Range") or "")
                if "/" in cr:
                    tail = cr.rsplit("/", 1)[-1].strip()
                    if tail.isdigit():
                        total_bytes = int(tail)
            else:
                cl = str(headers.get("Content-Length") or "").strip()
                if cl.isdigit():
                    total_bytes = int(cl)
            duration_s = int(getattr(song, "duration_s", 0) or 0)
            if total_bytes and duration_s >= 45:
                min_expected = max(300_000, min(duration_s * 4_000, 600_000))
                if total_bytes < min_expected:
                    return f"音频体积异常偏小（{total_bytes} 字节），疑似短提示音"
            iter_fn = getattr(response, "iter_content", None)
            if callable(iter_fn):
                head = b""
                for chunk in iter_fn(chunk_size=64):
                    if isinstance(chunk, (bytes, bytearray)):
                        head += bytes(chunk)
                    if len(head) >= 64:
                        break
                if len(head) >= 4 and not is_valid_audio_header(head[:64]):
                    return "音频文件头异常（疑似加密格式或错误页）"
            return None
        finally:
            response.close()

    def forward(self, response: Any, chunk_size: int = 64 * 1024) -> Iterator[bytes]:
        """把上游的分段响应原样转发，**不写缓存**。

        只用于「未缓存 + 客户端要跳转」那种 206：这段字节是从中间开始的，
        拼进缓存文件会错位。
        """
        try:
            for chunk in response.iter_content(chunk_size=chunk_size):
                if chunk:
                    yield chunk
        finally:
            response.close()

    def relay(self, response: Any, target: Path, temp_path: Path, chunk_size: int = 64 * 1024) -> Iterator[bytes]:
        """边吐给播放器边写缓存；中断就丢掉半截文件，不污染缓存。"""
        expected = int(response.headers.get("Content-Length") or 0)
        written, completed = 0, False
        # 正在中转的流要占住出口，后台补缓存看见它就不插队（见 cache_played_async）
        self._enter_relay()
        try:
            with temp_path.open("wb") as fp:
                for chunk in response.iter_content(chunk_size=chunk_size):
                    if not chunk:
                        continue
                    fp.write(chunk)
                    written += len(chunk)
                    yield chunk
            # 只有上游给了长度、而且一颗字节不差地收满，才算「这一份是完整的」。
            # 没有 Content-Length（chunked）时无法判断上游是不是提前掐断——
            # 那种半截文件一旦进了缓存就会一直被当成整首播，宁可这次不缓存。
            completed = expected > 0 and written >= expected
            if not completed and written and expected == 0:
                timing_log(f"上游没给长度，这次只转发不缓存：{target.name}")
        finally:
            self._exit_relay()
            response.close()
            if completed:
                if target.suffix.lower() not in AUDIO_SUFFIXES or not is_valid_audio_bytes(temp_path):
                    timing_log(f"音频头校验未通过（可能为加密/错误页），丢弃不落盘：{target.name}")
                    temp_path.unlink(missing_ok=True)
                else:
                    try:
                        temp_path.replace(target)
                    except OSError:
                        # Windows 上目标正被 Range 读占用时会失败：这份就当没下过，
                        # 不能让异常冒泡把整个响应打断
                        temp_path.unlink(missing_ok=True)
            else:
                temp_path.unlink(missing_ok=True)

    # ------------------------------------------------------------------ 歌词
    def lyric(self, item_id: str) -> str:
        song = self.get_song(item_id, refresh_url=False)
        text = clean(getattr(song, "lyric", None))  # 从 Redis 重建的对象可能没这个字段
        if text:
            return text
        lrc = self.cache_path(song).with_suffix(".lrc")
        if not lrc.exists():
            old_lrc = self._legacy_cache_path(song).with_suffix(".lrc")
            if old_lrc.exists():
                lrc = old_lrc
        if lrc.exists():
            return lrc.read_text(encoding="utf-8", errors="ignore")
        # 若 Redis 已有缓存的增强歌词（KRC），直接折算成标准 LRC（~1ms），不必再花 3 秒去拉 newlyric.kuwo.cn
        cached_enhanced = self.storage.load_lyrics(item_id)
        if isinstance(cached_enhanced, dict) and cached_enhanced.get("lines"):
            lrc_lines: list[str] = []
            for entry in cached_enhanced["lines"]:
                if not isinstance(entry, dict):
                    continue
                line_text = str(entry.get("text") or "").strip()
                if not line_text:
                    continue
                start_ms = max(int(entry.get("start") or 0), 0)
                minutes, rem_ms = divmod(start_ms, 60_000)
                seconds, cs = divmod(rem_ms, 1000)
                lrc_lines.append(f"[{minutes:02d}:{seconds:02d}.{cs // 10:02d}]{line_text}")
            if lrc_lines:
                rendered = "\n".join(lrc_lines)
                try:
                    song.lyric = rendered
                except Exception:
                    pass
                return rendered
        # 酷我极速搜索阶段不预拉 LRC；客户端明确请求纯文本歌词时再按需拉一次并缓存到内存
        if getattr(song, "source", None) == "KuwoMusicClient" and getattr(song, "identifier", None):
            fetched = fetch_kuwo_lyric(str(song.identifier))
            if fetched:
                try:
                    song.lyric = fetched
                except Exception:
                    pass
                return fetched
        return ""

    # -------------------------------------------------- 听过后后台补缓存
    def cache_played_async(self, item_id: str) -> None:
        """302 播放后异步补一份本地缓存；不阻塞这次请求。

        默认关（``TONICUISC_CACHE_PLAYED=0``）：3M 出口的机器上，后台下载一首歌
        会顶掉正在播放的带宽。打开后也只在没有正在中转的流时才排队，并发受
        ``TONICUISC_CACHE_PLAYBACK_WORKERS`` 限制；同一首歌由 ``ensure_file``
        自己的锁去重，不会重复下载。
        """
        if not SETTINGS.cache_played:
            return
        self._queue_cache_fill(item_id)

    def fill_cache_async(self, item_id: str) -> str:
        """按客户端明确要求补缓存（``POST /api/cache/{id}`` 用）。

        不受 ``TONICUISC_CACHE_PLAYED`` 约束——那是「服务端自作主张补」的开关，
        这里是客户端点名要的。仍然守住两条底线：有流正在中转时不插队（3M 出口），
        并发受同一个有界池限制。

        返回 ``cached``（本地已经整首）/ ``queued`` / ``busy``（正在中转或池已关）
        / ``unknown``（这首歌服务端不认识）。
        """
        try:
            song = self.get_song(item_id, refresh_url=False)
        except SongNotFound:
            return "unknown"
        if self._migrate_legacy(song, self.cache_path(song)) is not None:
            return "cached"
        return "queued" if self._queue_cache_fill(item_id) else "busy"

    def _queue_cache_fill(self, item_id: str) -> bool:
        """把补缓存任务丢进有界池；正在中转 / 池已关时返回 False。"""
        with self._relay_lock:
            if self._relay_inflight > 0:
                return False
        pool = self._ensure_cache_pool()
        if pool is None:
            return False
        try:
            pool.submit(self._cache_played_work, item_id)
        except RuntimeError:  # 池已关闭（进程正在退出）
            return False
        return True

    def _ensure_cache_pool(self) -> Any | None:
        """懒建后台补缓存池：并发上限由 ``TONICUISC_CACHE_PLAYBACK_WORKERS`` 定。"""
        pool = self._cache_playback_pool
        if pool is not None:
            return pool
        with self._locks_guard:
            if self._cache_playback_pool is None:
                workers = max(SETTINGS.cache_playback_workers, 1)
                self._cache_playback_pool = ThreadPoolExecutor(
                    max_workers=workers, thread_name_prefix="cacheplay"
                )
            return self._cache_playback_pool

    def _cache_played_work(self, item_id: str) -> None:
        try:
            self.ensure_file(item_id)
        except Exception as exc:
            # 补缓存失败绝不能影响播放；下次再听会再试一次
            timing_log(f"后台补缓存失败（忽略）{item_id}: {type(exc).__name__}: {exc}")

    def close_cache_playback_pool(self) -> None:
        """退出前收掉后台补缓存线程池。"""
        with self._locks_guard:
            pool, self._cache_playback_pool = self._cache_playback_pool, None
        if pool is not None:
            pool.shutdown(wait=False, cancel_futures=True)
