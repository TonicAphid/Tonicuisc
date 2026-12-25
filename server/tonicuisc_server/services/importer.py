"""从其他音乐 App 的分享链接导入歌单（当前支持 QQ 音乐公开歌单）。

不接任何第三方授权 / API：从分享链接里抠出歌单 id，直接请求 QQ 音乐网页版
自己的歌单数据接口，拿到歌单名和曲目，再逐首用**现有音源**搜索、匹配成内部
歌曲 id，最后写成一个新歌单。

几个刻意的选择：

* **只认 ``y.qq.com`` 的链接**，而且真正请求的地址是我们自己拼的（只把校验过的
  数字歌单 id 当参数），用户传的 URL 本身永远不会被请求——避免把这里变成任意
  URL 抓取器（SSRF）；
* **后台任务**：61 首逐首搜索要一两分钟，接口立即返回 ``job_id``，客户端轮询进度；
* **匹配不到就列出来**（``unmatched``），不猜、不静默丢歌；
* 写歌单复用 ``create_playlist`` / ``add_playlist_item``，天然幂等：同一首歌不会加两遍。
"""

from __future__ import annotations

import re
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from typing import Any, Callable
from urllib.parse import parse_qs, urlsplit

import requests
from requests.adapters import HTTPAdapter

_ORIG_REQUESTS_GET = requests.get
_HTTP_SESSION = requests.Session()
_HTTP_ADAPTER = HTTPAdapter(pool_connections=8, pool_maxsize=16)
_HTTP_SESSION.mount("https://", _HTTP_ADAPTER)
_HTTP_SESSION.mount("http://", _HTTP_ADAPTER)

from .qqmusic import cover_url_for_album
from .song_item import meta_to_item

#: QQ 网页版歌单数据接口（两个边缘节点，和封面查询一样一个抽风就换另一个）。
QQ_PLAYLIST_HOSTS = ("c.y.qq.com", "c6.y.qq.com")
QQ_PLAYLIST_PATH = "/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg"

#: 一个歌单最多导这么多首（QQ 的歌单上限是 1000，先留个余量防跑飞）。
MAX_TRACKS = 1000
#: 每个账户同时最多跑几个导入任务（每首都要搜一次音源，别让人一口气开十个）。
MAX_ACTIVE_PER_USER = 2

#: 一次同时搜几首（导入是逐首网络搜索，串行太慢；8 路和封面线程池一个量级）。
SEARCH_CONCURRENCY = 8

#: 只留字母数字、汉字、日文假名和韩文，用来判断「是不是同一首」。
#: 韩文/日文必须保留：QQ 歌单里大量是「韩语标题 (中文翻译)」，把韩文过滤掉就只剩空串。
_NORMALIZE_RE = re.compile(
    r"[^0-9a-z\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af\u1100-\u11ff\u3130-\u318f]+"
)
#: 歌名 / 歌手里的「(Live)」「（伴奏）」这类括号内容，匹配时单独当一个候选。
_BRACKET_RE = re.compile(r"[\(（\[【][^\)）\]】]*[\)）\]】]")
#: 多个歌手之间的分隔符（"Mad Clown & 金娜英"、"CHEN/伯贤"）。
_ARTIST_SPLIT_RE = re.compile(r"[/,，、;&＆+＋]|(?:\bfeat\.?|\bft\.?)", re.IGNORECASE)

_HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    ),
    "Referer": "https://y.qq.com/",
    "Accept": "application/json, text/plain, */*",
}

#: 任务状态：排队 / 进行中 / 完成 / 失败 / 已取消
TERMINAL_STATES = frozenset({"done", "failed", "cancelled"})


class ImportSourceError(RuntimeError):
    """拉取源歌单失败（网络 / 接口 / 歌单不存在 / 未公开）。"""


class ImportBusy(RuntimeError):
    """同一个账户同时跑的导入任务太多了。"""


@dataclass(slots=True)
class QQTrack:
    """QQ 歌单里的一首歌（只有匹配所需的字段）。"""

    title: str
    artists: str
    album: str = ""
    album_mid: str = ""

    def keyword(self) -> str:
        return " ".join(part for part in (self.title, self.artists) if part)


@dataclass(slots=True)
class QQPlaylist:
    disstid: str
    name: str
    cover: str = ""
    songs: list[QQTrack] = field(default_factory=list)


def _is_playlist_id(value: str) -> bool:
    """歌单 id 只接受 ASCII 数字（``str.isdigit()`` 会把全角数字也放进来）。"""
    return bool(value) and value.isascii() and value.isdigit()


def playlist_id_from_url(value: str) -> str:
    """从 QQ 音乐分享链接（或纯数字 id）里取出歌单 ``disstid``。

    只放行 ``y.qq.com`` 及其子域；别的域名一律拒绝——真正的请求地址是我们自己
    拼的，所以不存在「拿用户 URL 去打内网」的问题。
    """
    raw = (value or "").strip()
    if not raw:
        raise ValueError("请提供 QQ 音乐歌单链接或歌单 id")
    if _is_playlist_id(raw):
        return raw

    parsed = urlsplit(raw)
    if parsed.scheme not in {"http", "https"}:
        raise ValueError("链接要以 http(s):// 开头，或者直接填纯数字歌单 id")
    host = (parsed.hostname or "").lower().rstrip(".")
    if host != "y.qq.com" and not host.endswith(".y.qq.com"):
        raise ValueError("只支持 y.qq.com 的 QQ 音乐歌单链接")

    parts = [part for part in parsed.path.split("/") if part]
    for index, part in enumerate(parts[:-1]):
        # /n/ryqq_v2/playlist/9659393897、/n/ryqq/playlist/9659393897 之类
        if part in {"playlist", "playlistdetail"} and _is_playlist_id(parts[index + 1]):
            return parts[index + 1]

    query = parse_qs(parsed.query)
    for key in ("disstid", "id", "playlist_id"):
        candidate = (query.get(key) or [""])[0].strip()
        if _is_playlist_id(candidate):
            return candidate
    raise ValueError("链接里没找到歌单 id，请用 /playlist/<id> 这种分享链接")


def _fetch_payload(host: str, disstid: str, timeout: float) -> dict[str, Any]:
    """向一个 QQ 节点要歌单数据；任何异常响应都直接抛，让上层换节点 / 重试。"""
    getter = _HTTP_SESSION.get if requests.get is _ORIG_REQUESTS_GET else requests.get
    resp = getter(
        f"https://{host}{QQ_PLAYLIST_PATH}",
        params={
            "type": 1,
            "json": 1,
            "utf8": 1,
            "onlysong": 0,
            "disstid": disstid,
            "format": "json",
            "g_tk": 5381,
            "inCharset": "utf8",
            "outCharset": "utf-8",
            "platform": "yqq.json",
            "needNewCode": 0,
            "loginUin": 0,
            "hostUin": 0,
        },
        headers=_HEADERS,
        timeout=timeout,
    )
    resp.raise_for_status()
    payload = resp.json()
    if not isinstance(payload, dict):
        raise ImportSourceError(f"{host} 返回的不是 JSON 对象")
    code = payload.get("code")
    if code not in (0, None):
        raise ImportSourceError(f"{host} 返回 code={code!r}")
    return payload


def fetch_qq_playlist(disstid: str, timeout: float = 12.0) -> QQPlaylist:
    """拉一个公开 QQ 歌单。两个节点 + 一轮重试；歌单不存在 / 未公开直接报错。"""
    last_error = "未知错误"
    for attempt in range(2):
        for host in QQ_PLAYLIST_HOSTS:
            try:
                payload = _fetch_payload(host, disstid, timeout)
            except Exception as exc:  # 网络 / 5xx / 返回 HTML / code != 0
                last_error = f"{host}: {type(exc).__name__}: {exc}"
                continue

            cdlist = payload.get("cdlist")
            if not isinstance(cdlist, list) or not cdlist:
                # 接口正常返回但没有歌单：不存在、没公开、或者需要登录，重试也没用
                raise ImportSourceError("QQ 歌单不存在、未公开，或者需要登录才能查看")
            cd = cdlist[0]
            if not isinstance(cd, dict):
                raise ImportSourceError("QQ 返回的歌单数据格式不对")

            songs: list[QQTrack] = []
            for entry in cd.get("songlist") or []:
                if not isinstance(entry, dict):
                    continue
                title = str(entry.get("songname") or entry.get("name") or "").strip()
                if not title:
                    continue
                artists = "/".join(
                    str(singer.get("name") or "").strip()
                    for singer in (entry.get("singer") or [])
                    if isinstance(singer, dict) and str(singer.get("name") or "").strip()
                )
                songs.append(
                    QQTrack(
                        title=title,
                        artists=artists,
                        album=str(entry.get("albumname") or "").strip(),
                        album_mid=str(entry.get("albummid") or "").strip(),
                    )
                )
                if len(songs) >= MAX_TRACKS:
                    break

            return QQPlaylist(
                disstid=disstid,
                name=str(cd.get("dissname") or "QQ 歌单").strip() or "QQ 歌单",
                cover=str(cd.get("logo") or "").strip(),
                songs=songs,
            )
        if attempt == 0:
            time.sleep(0.5)

    raise ImportSourceError(f"拉取 QQ 歌单失败（{last_error}）")


def _normalize(text: str) -> str:
    return _NORMALIZE_RE.sub("", (text or "").lower())


def _title_candidates(text: str) -> tuple[set[str], set[str]]:
    """歌名的几种可能写法：``(主标题候选, 括号里的翻译候选)``。

    QQ 的曲目经常是「다시 너를 (再次见到你)」这种「原名 + 翻译」，音源上可能只叫
    「다시 너를」也可能只叫「再次见到你」——三种写法都拿来比才不会漏。
    """
    raw = text or ""
    main = {_normalize(raw), _normalize(_BRACKET_RE.sub("", raw))}
    extra = {_normalize(match.group(0)[1:-1]) for match in _BRACKET_RE.finditer(raw)}
    return main - {""}, extra - {""}


def _artist_tokens(text: str) -> set[str]:
    """把「Mad Clown (매드 클라운)/金娜英 (김나영)」拆成一组可比较的名字。"""
    raw = text or ""
    tokens = {_normalize(match.group(0)[1:-1]) for match in _BRACKET_RE.finditer(raw)}
    tokens.update(_normalize(part) for part in _ARTIST_SPLIT_RE.split(_BRACKET_RE.sub(" ", raw)))
    tokens.discard("")
    return tokens


def _same_song(item: dict[str, Any], title: str, artists: str) -> bool:
    """搜索结果和 QQ 曲目是不是同一首：歌名有一种写法对得上 + 至少一个歌手重合。"""
    want_main, want_extra = _title_candidates(title)
    got_main, got_extra = _title_candidates(str(item.get("name") or ""))
    if not want_main or not got_main:
        return False

    title_ok = bool(
        (want_main & got_main) or (want_main & got_extra) or (want_extra & got_main) or (want_extra & got_extra)
    )
    if not title_ok:
        # 只在**主标题**之间做「短名包含」；括号里的翻译词太泛（Angel、For You），不做包含匹配
        for want in want_main:
            for got in got_main:
                shorter, longer = sorted((want, got), key=len)
                if len(shorter) >= 4 and shorter in longer:
                    title_ok = True
                    break
            if title_ok:
                break
    if not title_ok:
        return False

    want_artists = _artist_tokens(artists)
    if not want_artists:
        return True  # QQ 曲目没歌手，只能靠歌名
    got_artists = _artist_tokens(str(item.get("singers") or ""))
    if not got_artists:
        return False
    for want in want_artists:
        for got in got_artists:
            # EXO-K / EXO-M 这类小分队也算同一个歌手
            if want == got or (len(want) >= 3 and len(got) >= 3 and (want.startswith(got) or got.startswith(want))):
                return True
    return False


def match_item(items: list[dict[str, Any]], title: str, artists: str) -> dict[str, Any] | None:
    """从搜索结果里挑第一首「确实是它」的；挑不到返回 ``None``（不猜）。"""
    for item in items:
        if isinstance(item, dict) and item.get("id") and _same_song(item, title, artists):
            return item
    return None


def _clean_description(text: str, limit: int = 300) -> str:
    return (text or "").strip()[:limit]


@dataclass
class ImportJob:
    """一次导入任务的全部状态（工作线程写、接口线程读）。"""

    id: str
    user_id: str
    url: str
    disstid: str
    state: str = "queued"
    message: str = ""
    source_name: str = ""
    source_cover: str = ""
    playlist_id: str = ""
    total: int = 0
    matched: int = 0
    unmatched: list[dict[str, str]] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)
    created: float = field(default_factory=time.time)
    updated: float = field(default_factory=time.time)
    cancel: threading.Event = field(default_factory=threading.Event, repr=False)

    def view(self) -> dict[str, Any]:
        done = self.matched + len(self.unmatched)
        return {
            "id": self.id,
            "state": self.state,
            "url": self.url,
            "disstid": self.disstid,
            "source_name": self.source_name,
            "source_cover": self.source_cover,
            "playlist_id": self.playlist_id,
            "total": self.total,
            "matched": self.matched,
            "unmatched_count": len(self.unmatched),
            "done": done,
            # 还没拉到歌单时 total=0，进度按 0 算，别除零
            "progress": round(done / self.total, 3) if self.total else 0.0,
            "unmatched": list(self.unmatched),
            "errors": list(self.errors)[:50],
            "message": self.message,
            "created": self.created,
            "updated": self.updated,
        }


class ImportManager:
    """进程内的导入任务表 + 后台线程池（服务重启后任务丢失，歌单本身已经落库）。"""

    def __init__(
        self,
        storage: Any,
        search: Callable[..., list[dict[str, Any]]],
        *,
        workers: int = 2,
        max_jobs: int = 100,
    ) -> None:
        self._storage = storage
        self._search = search
        self._jobs: dict[str, ImportJob] = {}
        self._lock = threading.Lock()
        self._max_jobs = max_jobs
        self._pool = ThreadPoolExecutor(max_workers=max(workers, 1), thread_name_prefix="songimport")
        #: 逐首搜索的并发池：同一时刻最多 SEARCH_CONCURRENCY 个音源搜索，
        #: 多个导入任务共享它，避免「2 个任务 × 8 路」把上游打爆。
        self._search_pool = ThreadPoolExecutor(max_workers=SEARCH_CONCURRENCY, thread_name_prefix="import-search")

    # ------------------------------------------------------------------ 对外
    def submit(self, user_id: str, url: str, sources: list[str] | None = None, public: bool = False) -> dict[str, Any]:
        """建一个导入任务并排队；参数不合法抛 ``ValueError``，任务太多抛 ``ImportBusy``。"""
        disstid = playlist_id_from_url(url)
        with self._lock:
            active = sum(
                1
                for job in self._jobs.values()
                if job.user_id == user_id and job.state not in TERMINAL_STATES
            )
            if active >= MAX_ACTIVE_PER_USER:
                raise ImportBusy(f"同时最多跑 {MAX_ACTIVE_PER_USER} 个导入任务，等前面的跑完再试")
            job = ImportJob(id=uuid.uuid4().hex[:12], user_id=user_id, url=url.strip(), disstid=disstid)
            self._jobs[job.id] = job
            self._prune()
        self._pool.submit(self._run, job, sources, public)
        return job.view()

    def get(self, job_id: str, user_id: str) -> dict[str, Any] | None:
        with self._lock:
            job = self._jobs.get(job_id)
            if job is None or job.user_id != user_id:
                return None
            return job.view()

    def list_jobs(self, user_id: str, limit: int = 20) -> list[dict[str, Any]]:
        with self._lock:
            jobs = sorted(
                (job for job in self._jobs.values() if job.user_id == user_id),
                key=lambda job: job.created,
                reverse=True,
            )
            return [job.view() for job in jobs[: max(limit, 1)]]

    def cancel(self, job_id: str, user_id: str) -> dict[str, Any] | None:
        """取消：已经导入的歌曲会留在歌单里（不删数据，用户自己决定）。"""
        with self._lock:
            job = self._jobs.get(job_id)
            if job is None or job.user_id != user_id:
                return None
            if job.state not in TERMINAL_STATES:
                job.cancel.set()
                job.state = "cancelled"
                job.updated = time.time()
            return job.view()

    def shutdown(self, wait: bool = False) -> None:
        with self._lock:
            for job in self._jobs.values():
                if job.state not in TERMINAL_STATES:
                    job.cancel.set()
            self._jobs.clear()
        self._pool.shutdown(wait=wait, cancel_futures=True)
        self._search_pool.shutdown(wait=False, cancel_futures=True)

    # ------------------------------------------------------------------ 内部
    def _prune(self) -> None:
        """任务表别无限长：超过上限时先扔最早结束的那些。"""
        if len(self._jobs) <= self._max_jobs:
            return
        terminal = sorted(
            (job for job in self._jobs.values() if job.state in TERMINAL_STATES),
            key=lambda job: job.updated,
        )
        for job in terminal[: len(self._jobs) - self._max_jobs]:
            self._jobs.pop(job.id, None)

    def _touch(self, job: ImportJob) -> None:
        job.updated = time.time()

    def _finish(self, job: ImportJob, state: str) -> None:
        """任务收尾：一首都没匹配上就把空歌单删掉，别在用户歌单列表里留垃圾。"""
        if job.matched == 0 and job.playlist_id:
            try:
                self._storage.delete_playlist(job.user_id, job.playlist_id)
            except Exception:
                pass
            job.playlist_id = ""
        if state == "done" and job.matched == 0 and not job.message:
            job.message = "没有匹配到任何歌曲"
        job.state = state
        self._touch(job)

    def _run(self, job: ImportJob, sources: list[str] | None, public: bool) -> None:
        try:
            job.state = "running"
            self._touch(job)
            playlist = fetch_qq_playlist(job.disstid)
            job.source_name = playlist.name
            job.source_cover = playlist.cover
            job.total = len(playlist.songs)
            self._touch(job)
            if job.cancel.is_set():  # 拉歌单期间被取消：别再多建一个空歌单
                self._finish(job, "cancelled")
                return

            created = self._storage.create_playlist(
                job.user_id,
                playlist.name,
                _clean_description(f"从 QQ 音乐导入：{job.url}"),
                public=public,
            )
            job.playlist_id = str(created.get("id") or "")
            self._touch(job)

            for start in range(0, len(playlist.songs), SEARCH_CONCURRENCY):
                if job.cancel.is_set():
                    self._finish(job, "cancelled")
                    return
                batch = playlist.songs[start : start + SEARCH_CONCURRENCY]
                # 一批并发搜、按原顺序写：歌单顺序和 QQ 歌单一致，速度是串行的 ~8 倍
                outcomes = list(self._search_pool.map(lambda track: self._search_track(track, sources), batch))
                for track, item, error in outcomes:
                    self._apply_track(job, track, item, error)
                self._touch(job)

            self._finish(job, "cancelled" if job.cancel.is_set() else "done")
        except ImportSourceError as exc:
            job.message = str(exc)
            self._finish(job, "failed")
        except Exception as exc:  # 兜底：任务不能一直挂在 running
            job.message = f"{type(exc).__name__}: {exc}"
            self._finish(job, "failed")

    def _search_track(
        self, track: QQTrack, sources: list[str] | None
    ) -> tuple[QQTrack, dict[str, Any] | None, str | None]:
        """只做「搜 + 匹配」，不碰歌单（跑在搜索池里）；失败重试一次。"""
        last_error = ""
        for attempt in range(2):
            try:
                # warm_covers=False：导入一次几十首，每首再预热门 10 张 QQ 封面纯属添乱
                results = self._search(track.keyword(), sources=sources, limit=10, warm_covers=False) or []
            except Exception as exc:
                last_error = f"{type(exc).__name__}: {exc}"
                if attempt == 0:
                    time.sleep(0.3)
                continue
            return track, match_item(results, track.title, track.artists), None
        return track, None, last_error

    def _apply_track(
        self,
        job: ImportJob,
        track: QQTrack,
        item: dict[str, Any] | None,
        error: str | None,
    ) -> None:
        if error:
            # 单首搜索失败不算整单失败：记下来，继续下一首
            job.errors.append(f"{track.title} - {track.artists}: {error}")
            job.unmatched.append(
                {"title": track.title, "artists": track.artists, "album": track.album, "reason": "搜索失败"}
            )
            return
        if item is None:
            job.unmatched.append(
                {"title": track.title, "artists": track.artists, "album": track.album, "reason": "没有匹配到"}
            )
            return

        song_id = str(item.get("id") or "")
        # QQ 那边本来就给了 albummid，直接写成封面缓存：导入完就有高清封面，不用再查一次
        if track.album_mid and song_id:
            try:
                self._storage.set_qq_cover(song_id, cover_url_for_album(track.album_mid))
            except Exception:
                pass

        try:
            self._storage.add_playlist_item(job.user_id, job.playlist_id, self._snapshot(item))
        except Exception as exc:
            job.errors.append(f"{track.title}: 写入歌单失败 {type(exc).__name__}: {exc}")
            job.unmatched.append(
                {"title": track.title, "artists": track.artists, "album": track.album, "reason": "写入歌单失败"}
            )
            return
        job.matched += 1

    def _snapshot(self, item: dict[str, Any]) -> dict[str, Any]:
        """优先用服务端库里的元信息（和 /api/playlists 加歌时一致），拿不到就用搜索结果本身。"""
        item_id = str(item.get("id") or "")
        try:
            meta = self._storage.song_meta(item_id)
            if meta:
                cover = self._storage.qq_cover_of(item_id)
                return meta_to_item(item_id, meta, qq_cover=cover)
        except Exception:
            pass
        return item
