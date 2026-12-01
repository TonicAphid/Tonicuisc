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
from collections.abc import Iterator
from pathlib import Path
from typing import TYPE_CHECKING, Any

import requests

from ..core.config import SETTINGS
from ..core.constants import AUDIO_SUFFIXES, SEARCH_RESIDUE_MAX_AGE, USER_AGENT
from ..core.errors import DownloadFailed
from ..core.logging import download_log, timing_log
from ..core.text import clean
from ..core.locks import bounded_lock

if TYPE_CHECKING:
    from ..storage import Storage

#: 两次「按容量清缓存」之间至少隔多久（秒）
FILE_PRUNE_INTERVAL = 300.0


def _megabytes(value: float) -> str:
    """字节（或字节/秒）→ 保留一位小数的 MB。"""
    return f"{value / (1024 * 1024):.1f}"


class DownloadMixin:
    """宿主需要提供：``files_dir``、``work_dir``、``_download_locks``、``_locks_guard``，
    以及 ``get_song()`` / ``_refresh()`` / ``client``。"""

    if TYPE_CHECKING:
        files_dir: Path
        work_dir: Path
        storage: Storage

    # ------------------------------------------------------------------ 路径
    def _lock_for(self, item_id: str) -> threading.Lock:
        return bounded_lock(self._download_locks, self._locks_guard, item_id)

    def cache_path(self, song: Any) -> Path:
        """稳定的缓存文件名：<音源>_<id>.<格式>。

        ``ext`` 是音源给的元数据，必须洗成纯后缀：``../../x`` 这种能把文件写出
        ``files_dir`` 之外（写文件和读歌词都会跟着越界）。
        """
        raw_ext = clean(getattr(song, "ext", "") or "").lstrip(".")
        ext = re.sub(r"[^A-Za-z0-9]", "", raw_ext).lower()[:8] or "mp3"
        stem = re.sub(r'[\\/:*?"<>|]', "_", f"{song.source}_{song.identifier}")
        return self.files_dir / f"{stem}.{ext}"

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
        if target.exists() and target.stat().st_size > 0:
            return target
        with self._lock_for(item_id):
            if target.exists() and target.stat().st_size > 0:
                return target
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
        """已经下载好的文件就返回路径，否则返回 None（不会再触发下载）。"""
        song = self.get_song(item_id)
        target = self.cache_path(song)
        if target.exists() and target.stat().st_size > 0:
            return target
        legacy = self._legacy_path(song)
        if legacy is not None and legacy.exists() and legacy.stat().st_size > 0:
            return self._promote(legacy, target)
        return None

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
            response = requests.get(url, stream=True, timeout=timeout, headers=headers or {"User-Agent": USER_AGENT})
        response.raise_for_status()
        return response

    def url_alive(self, song: Any, url: str, *, timeout: tuple[float, float] = (4.0, 6.0)) -> str | None:
        """探一下直链现在还能不能用；能用返回 ``None``，否则返回原因。

        为什么要探：``/api/url`` 返回的是**搜索那一刻**缓存下来的 CDN 直链，酷我的
        链接带时效，过一会儿就是 403。客户端拿到这种链接交给播放器，表现是
        「一点声音都没有」——播放器的错误事件在部分后端上会被吞掉（见
        `player_controller.dart` 的看门狗注释），所以必须在服务端先验一次。

        只取 1 个字节（``Range: bytes=0-1``），拿到响应头就断开，代价很小。
        """
        if not isinstance(url, str) or not url.startswith("http"):
            return "没有可用直链"
        try:
            response = self._open_url(song, url, timeout=timeout, extra_headers={"Range": "bytes=0-1"})
        except Exception as exc:
            return str(exc) or exc.__class__.__name__
        try:
            return None
        finally:
            response.close()

    def forward(self, response: Any, chunk_size: int = 512 * 1024) -> Iterator[bytes]:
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

    def relay(self, response: Any, target: Path, temp_path: Path, chunk_size: int = 512 * 1024) -> Iterator[bytes]:
        """边吐给播放器边写缓存；中断就丢掉半截文件，不污染缓存。"""
        expected = int(response.headers.get("Content-Length") or 0)
        written, completed = 0, False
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
            response.close()
            if completed:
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
        song = self.get_song(item_id)
        text = clean(getattr(song, "lyric", None))  # 从 Redis 重建的对象可能没这个字段
        if text:
            return text
        lrc = self.cache_path(song).with_suffix(".lrc")
        if lrc.exists():
            return lrc.read_text(encoding="utf-8", errors="ignore")
        return ""
