"""音乐服务门面。

把几块拼起来，公共 API 就是这一个类：

* :class:`~tonicuisc_server.sources.SourceMixin`    —— musicdl 客户端、只搜选中音源
* :class:`~tonicuisc_server.searching.SearchMixin`  —— 搜索、分页、歌手页
* :class:`~tonicuisc_server.artwork.ArtworkMixin`   —— QQ 封面补充
* :class:`~tonicuisc_server.downloads.DownloadMixin`—— 下载、缓存、边下边播

这里只管：进程内的歌曲缓存（内存 + Redis 恢复）、直链。
"""

from __future__ import annotations

import threading
import time
from types import SimpleNamespace
from typing import Any

from .artwork import ArtworkMixin
from ..core.config import SETTINGS
from .downloads import DownloadMixin
from ..core.constants import (  # noqa: F401 - compat re-export, api/tests use these
    AUDIO_SUFFIXES,
    ITEM_TTL_SECONDS,
    SEARCH_RESIDUE_MAX_AGE,
    USER_AGENT,
)
from ..core.errors import DownloadFailed, SongNotFound  # noqa: F401
from ..core.logging import timing_log
from ..core.song_ids import resolve_song_id
from ..core.text import clean  # noqa: F401
from ..lyrics import LyricService
from .song_item import song_to_item  # noqa: F401
from .kuwo_fast import fallback_netease_audio, fallback_qq_audio, resolve_kuwo_song
from .netease_fast import resolve_netease_song
from .searching import SearchMixin
from .sources import SourceMixin
from ..storage import Storage, url_ttl_seconds

#: 内存歌曲缓存多久扫一次过期项（秒）。每次 ``_remember`` 都全表扫是纯浪费。
_PURGE_INTERVAL = 30.0


class MusicService(SourceMixin, SearchMixin, ArtworkMixin, DownloadMixin):
    def __init__(self) -> None:
        self._client: Any | None = None
        self._client_lock = threading.Lock()
        #: 后台软刷新 / 歌单导入专用音源客户端，与前台实时搜索彻底隔离锁
        self._bg_client: Any | None = None
        self._bg_client_lock = threading.Lock()
        self._songs: dict[str, tuple[Any, float]] = {}
        #: 保护 ``_songs`` / ``_url_fresh_until``：搜索线程、后台软刷新线程、
        #: 下载线程和请求线程都会写它，遍历时不加锁会偶发
        #: ``RuntimeError: dictionary changed size during iteration``（整个搜索 502）。
        #: 可重入，因为 ``_remember`` 里会再调 ``_purge``。
        self._songs_lock = threading.RLock()
        #: 这条直链还能用到什么时候（时间戳）。``/api/stream`` 的 302 靠它判断
        #: 「跳过去也是死链」，过期就不跳、改走本地缓存 / 中转，而不是把过期链接
        #: 甩给播放器（那是「点歌没声音」的主要来源之一）。
        self._url_fresh_until: dict[str, float] = {}
        self._last_purge = 0.0
        self._search_locks: dict[tuple[str, tuple[str, ...]], threading.Lock] = {}
        #: 正在后台「软刷新」的关键词（同一个关键词只跑一个）
        self._revalidating: set[tuple[str, tuple[str, ...]]] = set()
        self._download_locks: dict[str, threading.Lock] = {}
        #: 同一音源一次只跑一个搜索（抓取量字段是写在共享 client 上的，见 sources.py）
        self._source_locks: dict[str, threading.Lock] = {}
        self._bg_source_locks: dict[str, threading.Lock] = {}
        self._locks_guard = threading.Lock()
        #: 后台软刷新线程池（懒建，见 searching.py）
        self._revalidate_pool: Any | None = None
        self._last_song_prune = 0.0
        self._last_file_prune = 0.0
        #: QQ 封面：常驻线程池 + 正在查的歌曲（搜索预热和 /api/covers 共用同一批任务）
        #: 锁要可重入：`_submit_cover` 拿着它的时候会去 `_cover_executor()` 里再拿一次
        self._cover_lock = threading.RLock()
        self._cover_jobs: dict[str, Any] = {}
        self._cover_pool: Any | None = None
        #: 听过后后台补缓存：独立的有界池，默认不启用（见 DownloadMixin.cache_played_async）
        self._cache_playback_pool: Any | None = None
        #: 正在中转的流数量；>0 时后台补缓存不插队，免得抢 3M 出口
        self._relay_inflight = 0
        self._relay_lock = threading.Lock()
        self.work_dir = SETTINGS.work_dir
        self.work_dir.mkdir(parents=True, exist_ok=True)
        #: musicdl 每次搜索都会新建 "<时间戳> <关键词>" 目录，所以下载完要把文件
        #: 挪到这里，缓存才能跨搜索命中。
        self.files_dir = SETTINGS.cache_dir / "files"
        self.files_dir.mkdir(parents=True, exist_ok=True)
        #: 歌曲元信息 / 搜索结果缓存 / 账户 / 设备 / 收藏列表（都在 Redis 里）
        self.storage = Storage()
        #: 逐字歌词：缓存 + 后台抓取（酷狗 KRC 等，见 lyrics 包）
        self.lyrics = LyricService(self.storage)
        self._quiet: Any | None = None

    # ------------------------------------------------------------ 存储绑定
    @property
    def storage(self) -> Storage:
        return self._storage

    @storage.setter
    def storage(self, value: Storage) -> None:
        """换存储时同步歌词缓存（测试会注入 fakeredis，生产只赋值一次）。"""
        self._storage = value
        lyrics = getattr(self, "lyrics", None)
        if lyrics is not None:
            lyrics.storage = value

    # ------------------------------------------------------------ 歌曲内存缓存
    def close_lyrics(self) -> None:
        """退出前收掉歌词线程池（别让后台抓取拖住解释器退出）。"""
        self.lyrics.close()

    def _enter_relay(self) -> None:
        with self._relay_lock:
            self._relay_inflight += 1

    def _exit_relay(self) -> None:
        with self._relay_lock:
            self._relay_inflight = max(0, self._relay_inflight - 1)

    def _remember(self, song: Any) -> None:
        item = song_to_item(song)
        now = time.time()
        raw_url = getattr(song, "download_url", None)
        has_url = isinstance(raw_url, str) and raw_url.startswith("http")
        ttl = url_ttl_seconds(item.get("source")) if has_url else 0.0
        with self._songs_lock:
            self._songs[item["id"]] = (song, now + ITEM_TTL_SECONDS)
            if has_url:
                self._url_fresh_until[item["id"]] = now + ttl
            else:
                self._url_fresh_until.pop(item["id"], None)
            self._purge(now)
        self.storage.upsert_song(item, song, url_ttl=ttl)

    def _purge(self, now: float | None = None) -> None:
        """清掉过期的内存条目。

        以前每条 ``_remember`` 都全表扫一遍（一次搜索 15 条就扫 15 遍），现在按时间
        节流：最多每 ``_PURGE_INTERVAL`` 秒扫一次。扫描本身也走快照，避免并发写崩。
        """
        now = time.time() if now is None else now
        with self._songs_lock:
            if now - self._last_purge < _PURGE_INTERVAL:
                return
            self._last_purge = now
            for key, (_, deadline) in list(self._songs.items()):
                if deadline < now:
                    self._songs.pop(key, None)
                    self._url_fresh_until.pop(key, None)

    def get_song(self, item_id: str, *, refresh_url: bool = True) -> Any:
        # 内存里一律按哈希 id 存；老 id 的请求折算后也能命中同一条
        public = resolve_song_id(item_id)
        now = time.time()
        with self._songs_lock:
            entry = self._songs.get(public) or self._songs.get(item_id)
            fresh_until = self._url_fresh_until.get(public)
        if entry is not None and entry[1] >= now:
            song = entry[0]
            # 若此前由 refresh_url=False 恢复入内存且直链已过期（fresh_until <= 0），
            # 本次需要直链时再按需刷新一次。
            if refresh_url and fresh_until is not None and fresh_until <= 0.0:
                refreshed = self._refresh(song)
                if refreshed is not song:
                    with self._songs_lock:
                        self._songs[public] = (refreshed, now + ITEM_TTL_SECONDS)
                        self._url_fresh_until[public] = now + url_ttl_seconds(getattr(refreshed, "source", None))
                    return refreshed
            return song
        song = self._restore(item_id, refresh_url=refresh_url)
        if song is None:
            raise SongNotFound(item_id)
        return song

    def _restore(self, item_id: str, *, refresh_url: bool = True) -> Any | None:
        """内存没有就去 Redis 找；仅当 ``refresh_url=True`` 且直链过期时才联网刷新。"""
        payload = self.storage.load_song(item_id)
        if payload is None:
            return None
        song = self._rebuild(payload)
        if song is None:
            return None
        now = time.time()
        public = resolve_song_id(item_id)
        if self.storage.url_expired(item_id):
            if not refresh_url:
                with self._songs_lock:
                    self._songs[public] = (song, now + ITEM_TTL_SECONDS)
                    self._url_fresh_until[public] = 0.0
                return song
            refreshed = self._refresh(song)
            if refreshed is song:
                # 刷新失败：不写内存，下次请求再试一次
                return song
            with self._songs_lock:
                self._songs[public] = (refreshed, now + ITEM_TTL_SECONDS)
                self._url_fresh_until[public] = now + url_ttl_seconds(getattr(song, "source", None))
            return refreshed
        with self._songs_lock:
            self._songs[public] = (song, now + ITEM_TTL_SECONDS)
            self._url_fresh_until[public] = now + url_ttl_seconds(getattr(song, "source", None))
        return song

    def _rebuild(self, payload: dict[str, Any]) -> Any | None:
        try:
            from musicdl.musicdl import SongInfo  # 没有 musicdl 时退化成简单对象

            song = SongInfo.fromdict(payload)
            if song.identifier:
                return song
        except Exception:
            pass
        try:
            return SimpleNamespace(**payload)
        except Exception:
            return None

    def _refresh(self, song: Any) -> Any:
        """直链缺失或失效后刷新单首直链。失败返回原对象。

        酷我优先按 ``identifier`` 直接解析这一首（~0.2s，不重搜整页、不抢搜索锁）；
        酷我单曲直解失败后直接走 QQ 音乐 2 条兜底，**不再**整页重搜 30 首酷我（否则会白耗 60-90 秒）；
        其它音源才回退到关键词重搜。
        """
        source = str(getattr(song, "source", "") or "")
        t0 = time.monotonic()
        kuwo_attempted = False
        if source == "KuwoMusicClient" and getattr(song, "identifier", None):
            kuwo_attempted = True
            try:
                # 直接走 mobi.kuwo.cn 按音质直解 + 魔数/时长校验，不跑 musicdl 慢速第三方串行探测
                resolved = resolve_kuwo_song(song, source_client=None, timeout=3.0)
            except Exception:
                resolved = None
            if resolved is not None:
                try:
                    self._remember(resolved)
                except Exception:
                    pass
                return resolved

        if source == "NeteaseMusicClient" and getattr(song, "identifier", None):
            kuwo_attempted = True
            try:
                # 直接按网易云数字 song id 解析，过滤加密格式与 VIP 30s 试听，不整页重搜
                resolved = resolve_netease_song(song, work_dir=self.work_dir, timeout=3.0)
            except Exception:
                resolved = None
            if resolved is not None:
                try:
                    self._remember(resolved)
                except Exception:
                    pass
                return resolved

        keyword = " ".join(
            part for part in (str(getattr(song, "song_name", "") or ""), str(getattr(song, "singers", "") or "")) if part
        ).strip()
        if not keyword:
            return song

        if not kuwo_attempted:
            try:
                # 仅非酷我音源才关键词重搜原音源；allow_fast=False 防止掉回无直链极速搜索死循环
                results = self._search_selected(keyword, {source}, allow_fast=False)
            except Exception:
                results = {}
            for candidate in results.get(getattr(song, "source", None), []) or []:
                if str(getattr(candidate, "identifier", "")) == str(getattr(song, "identifier", "")):
                    cand_url = getattr(candidate, "download_url", None)
                    if isinstance(cand_url, str) and cand_url.startswith("http") and self.url_alive(candidate, cand_url) is None:
                        try:
                            self._remember(candidate)  # 入库失败不能把「已经拿到新直链」这件事也搞砸
                        except Exception:
                            pass
                        return candidate

        # 兜底策略：酷我已失败后不再串行等「QQ → 网易云」两轮，改为并行竞速：
        # - 总耗时由「两者相加」降为「最快可用源」（QQ 优先，NetEase 仅在 QQ 无原版/慢时接棒）；
        # - 保留原歌 ID 并写回 Redis 数据库。
        run_qq = source != "QQMusicClient"
        run_ne = source != "NeteaseMusicClient"
        if run_qq or run_ne:
            from concurrent.futures import ThreadPoolExecutor

            t_fb = time.monotonic()
            progress = self._quiet_progress()
            pool = ThreadPoolExecutor(max_workers=2)
            try:
                qq_future = (
                    pool.submit(fallback_qq_audio, song, work_dir=self.work_dir, progress=progress)
                    if run_qq
                    else None
                )
                ne_future = (
                    pool.submit(fallback_netease_audio, song, work_dir=self.work_dir, progress=progress)
                    if run_ne
                    else None
                )

                resolved_fb = None
                fb_label = ""
                if qq_future is not None:
                    try:
                        # 优先等 QQ 最多 2.5s；QQ 有可用原版直接秒用，失败或超时立刻看已在跑的网易云
                        qq_resolved = qq_future.result(timeout=2.5)
                    except Exception:
                        qq_resolved = None
                    if qq_resolved is not None:
                        resolved_fb = qq_resolved
                        fb_label = "QQ 音乐"

                if resolved_fb is None and ne_future is not None:
                    try:
                        remaining = max(0.5, 4.0 - (time.monotonic() - t_fb))
                        ne_resolved = ne_future.result(timeout=remaining)
                    except Exception:
                        ne_resolved = None
                    if ne_resolved is not None:
                        resolved_fb = ne_resolved
                        fb_label = "网易云音乐"
            finally:
                pool.shutdown(wait=False, cancel_futures=True)

            if resolved_fb is not None:
                now = time.monotonic()
                timing_log(
                    f"原音源不可用，已通过 {fb_label} 并行兜底补齐直链并入库: {keyword} "
                    f"(原源 {t_fb - t0:.2f}s → 兜底 {now - t_fb:.2f}s)"
                )
                try:
                    self._remember(resolved_fb)
                except Exception:
                    pass
                return resolved_fb
        return song

    # ------------------------------------------------------------------ 直链
    def is_url_stale(self, item_id: str) -> bool:
        """这条直链是不是「大概率已经过期」了（只查内存，不联网、不读 Redis）。

        ``/api/stream`` 用它决定还要不要 302：本地有整首、直链又过期了，跳过去
        只会让播放器先失败一次再回退——不如直接发本地文件。
        没有记录（比如刚重启）一律当「不知道」，照旧跳转，别凭空改变主路径。
        """
        with self._songs_lock:
            deadline = self._url_fresh_until.get(item_id)
            if deadline is None:
                deadline = self._url_fresh_until.get(resolve_song_id(item_id))
        return deadline is not None and deadline <= time.time()

    def direct_url(self, item_id: str, *, check: bool = True) -> dict[str, Any]:
        """音源直链。

        ``check=True``（默认，``/api/url`` 用）：先探一下链接现在通不通。App 是
        **盲播**这个地址的——403 之后播放器不一定报错，用户只看到「一点声音都没有」，
        所以这里必须先验一遍。

        ``check=False``（``/api/stream`` 的 302 用）：只拿链接、不探测。网页那边是
        ``<audio>`` 跟着 302 走，失败了会自己回退中转，**不需要**服务端替它决定。
        少了这次探测，既能省掉每次请求最多 6 秒的等待，也不会因为「服务器探不动、
        用户浏览器其实能连」而白退成中转（那台机器只有 3M 出口）。
        """
        song = self.get_song(item_id)
        # 从 Redis 重建出来的 payload 可能缺字段（老数据 / 手工写过），一律取不到就当没有，
        # 不能直接属性访问抛 AttributeError → 500
        url, problem = self._usable_url(song, check=check)
        # 延迟解析的歌（download_url 为空，url is None）即使 check=False（如 302 路径）也要现拿一次直链；
        # 已有链接但探测失败则只在 check=True 时刷新。
        if problem is not None and (check or url is None):
            refreshed = self._refresh(song)
            if refreshed is not song:
                song = refreshed
                url, problem = self._usable_url(song, check=check)
        if problem is not None or not isinstance(url, str):
            raise DownloadFailed(f"直链不可用（{problem or '未知原因'}），请改用中转播放")
        headers = {str(k): str(v) for k, v in dict(getattr(song, "default_download_headers", None) or {}).items()}
        cookies = dict(getattr(song, "default_download_cookies", None) or {})
        if cookies:
            headers["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
        return {
            "url": url,
            "headers": headers,
            "ext": clean(getattr(song, "ext", "") or "").lstrip("."),
        }

    def _usable_url(self, song: Any, *, check: bool = True) -> tuple[str | None, str | None]:
        """返回 (直链, 不可用原因)。不可用时原因不为 None。

        对同一条直链的「存活探测」做 10 分钟进程内记忆，避免每次切歌都阻塞探一遍 CDN（弱网下动辄多等 1~6 秒）。
        """
        url = getattr(song, "download_url", None)
        if not isinstance(url, str) or not url.startswith("http"):
            return None, "该歌曲没有可直接播放的链接"
        if not check:
            return url, None
        alive_cache: dict[str, float] = getattr(self, "_url_alive_cache", None)
        if alive_cache is None:
            alive_cache = {}
            self._url_alive_cache = alive_cache
        now = time.monotonic()
        if alive_cache.get(url, 0.0) > now:
            return url, None
        problem = self.url_alive(song, url)
        if problem is not None:
            alive_cache.pop(url, None)
            timing_log(
                f"直链失效，准备重搜: {clean(getattr(song, 'song_name', '') or '')}（{problem[:120]}）"
            )
            return url, problem
        if len(alive_cache) > 512:
            alive_cache.clear()
        alive_cache[url] = now + 600.0
        return url, None
