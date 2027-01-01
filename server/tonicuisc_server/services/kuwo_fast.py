"""酷我无锁极速搜索 + 按需单曲直链/歌词解析。

背景：musicdl 的 ``KuwoMusicClient.search()`` 在搜索阶段就会把每首歌的直链、
文件大小探测（新建 session）和完整 LRC 歌词全部拉一遍，还要写共享 client 上的
``search_size_per_source``（迫使并发搜索排队串行）。

这里把「搜索列表」和「单曲直链/歌词解析」拆开：

* :func:`fast_search_kuwo` —— 1 个无状态 HTTP GET 拿整页搜索结果（~0.2-0.4s，
  零锁完全并发），``download_url`` 留空延迟到真正点播时再取；
* :func:`resolve_kuwo_song` —— 按 ``identifier`` 直接向 ``mobi.kuwo.cn`` 解析
  这一首歌的直链（~0.15-0.3s，不再整页重搜 15 首）；
* :func:`fetch_kuwo_lyric` —— 仅在客户端请求纯文本 ``/api/lyric`` 且本地无缓存
  时按需拉取 LRC。

任何步骤出错都会优雅退回 musicdl 原生实现，不影响可用性。
"""

from __future__ import annotations

import html
import json
import re
from types import SimpleNamespace
from typing import Any
from urllib.parse import urlencode, urlsplit

import requests
from requests.adapters import HTTPAdapter

from ..core.constants import USER_AGENT
from ..core.mime import is_playable_ext, is_valid_audio_header

_KUWO_SEARCH_URL = "http://www.kuwo.cn/search/searchMusicBykeyWord"
_KUWO_MOBI_URL = "http://mobi.kuwo.cn/mobi.s"
_KUWO_LYRIC_URL = "http://newlyric.kuwo.cn/newlyric.lrc"

_KUWO_SEARCH_HEADERS = {
    "User-Agent": USER_AGENT,
    "Referer": "http://www.kuwo.cn/",
    "Accept": "application/json, text/plain, */*",
}
_KUWO_MOBI_HEADERS = {"User-Agent": "okhttp/3.10.0"}

_URL_RE = re.compile(r'https?://[^\s$"\'<>]+')

_SESSION = requests.Session()
_ADAPTER = HTTPAdapter(pool_connections=16, pool_maxsize=32)
_SESSION.mount("http://", _ADAPTER)
_SESSION.mount("https://", _ADAPTER)

_QQ_FALLBACK_LOCK = None
_QQ_FALLBACK_CLIENT = None
_NETEASE_FALLBACK_LOCK = None
_NETEASE_FALLBACK_CLIENT = None

# 兜底/原唱识别时避开的翻唱 / 二创关键词（仅在原关键词/歌名本身不含这些词时生效）
_UNWANTED_VARIANT_WORDS = (
    "翻唱",
    "cover",
    "dj",
    "remix",
    "伴奏",
    "instrumental",
    "karaoke",
    "live",
    "explicit",
    "house",
    "节奏版",
    "r&b版",
    "女声版",
    "男声版",
    "加快",
    "变速",
    "降调",
    "片段",
)

# QQ 音乐空间音频 / 杜比全景声 / 臻品母带文件名前缀（听感带明显空间/db音效且体积巨大，兜底时一律避开）
_SPATIAL_URL_PREFIXES = ("ai00", "aim0", "q000", "q001", "q0m0", "q0m1", "d00a", "d001", "d002")


def _is_spatial_or_dolby_url(url: str) -> bool:
    """判断直链是否为 QQ 杜比全景声 / 臻品全景声 / 臻品母带等带音效版本。"""
    filename = urlsplit(url).path.rsplit("/", 1)[-1].lower()
    if any(filename.startswith(prefix) for prefix in _SPATIAL_URL_PREFIXES):
        return True
    return "atmos" in filename or "dolby" in filename


def _install_stereo_only_qq_parser(client: Any) -> None:
    """让 QQ 兜底客户端只拉标准立体声（SQ 无损 / HQ 320k），避开杜比全景声与臻品音效，同时省去额外歌词请求。"""

    def _stereo_vkeys(search_result: dict, request_overrides: dict | None = None):
        from musicdl.modules.utils import SongInfo, SongInfoUtils, legalizestring, resp2json, safeextractfromdict

        song_id = search_result.get("mid") or search_result.get("songmid")
        if not song_id:
            return SongInfo(source=client.source)
        headers = {"user-agent": USER_AGENT}
        # 10=SQ无损FLAC, 8=HQ 320k, 9=HQ增强, 4=标准音质；避开 12(杜比)/13(臻品全景声)/14(臻品母带)
        for music_quality in (10, 8, 9, 4):
            try:
                resp = _SESSION.get(
                    f"https://api.vkeys.cn/music/tencent/song/link?mid={song_id}&quality={music_quality}",
                    headers=headers,
                    timeout=5.0,
                )
                resp.raise_for_status()
                download_result = resp2json(resp=resp)
                download_url = safeextractfromdict(download_result, ["data", "url"], None)
                if not isinstance(download_url, str) or not download_url.startswith("http"):
                    continue
                if _is_spatial_or_dolby_url(download_url):
                    continue
                ext = _ext_from_url(download_url, fallback="flac" if music_quality == 10 else "mp3")
                if not is_playable_ext(ext):
                    continue
                duration_s = int(float(search_result.get("interval", 0) or 0))
                ok, total_bytes = _probe_audio_url(download_url, headers, duration_s=duration_s, timeout=2.5)
                if not ok:
                    continue
                singers = legalizestring(
                    ", ".join(
                        s.get("name")
                        for s in (search_result.get("singer", []) or [])
                        if isinstance(s, dict) and s.get("name")
                    )
                )
                album_mid = (
                    safeextractfromdict(search_result, ["album", "mid"], "") or search_result.get("albummid") or ""
                )
                return SongInfo(
                    raw_data={"search": search_result, "download": download_result, "lyric": {}},
                    source=client.source,
                    song_name=legalizestring(search_result.get("title") or search_result.get("songname")),
                    singers=singers,
                    album=legalizestring(
                        safeextractfromdict(search_result, ["album", "title"], None) or search_result.get("albumname")
                    ),
                    ext=ext,
                    file_size_bytes=int(total_bytes or 0),
                    file_size="",
                    identifier=str(song_id),
                    duration_s=duration_s,
                    duration=SongInfoUtils.seconds2hms(duration_s),
                    lyric=None,
                    cover_url=f"https://y.gtimg.cn/music/photo_new/T002R800x800M000{album_mid}.jpg"
                    if album_mid
                    else "",
                    download_url=download_url,
                    download_url_status={"ok": True, "ext": ext, "download_url": download_url},
                    default_download_headers=headers,
                )
            except Exception:
                continue
        return SongInfo(source=client.source)

    client._parsewithvkeysapi = _stereo_vkeys


def _get_qq_fallback_client(work_dir: Any = None) -> Any | None:
    """懒加载轻量 QQMusicClient（每次只搜 2 首，仅作酷我失效/加密/登录过期时的最后兜底）。"""
    global _QQ_FALLBACK_CLIENT, _QQ_FALLBACK_LOCK
    import threading

    if _QQ_FALLBACK_LOCK is None:
        _QQ_FALLBACK_LOCK = threading.Lock()
    with _QQ_FALLBACK_LOCK:
        if _QQ_FALLBACK_CLIENT is not None:
            return _QQ_FALLBACK_CLIENT
        try:
            from musicdl.modules.sources import QQMusicClient

            kwargs: dict[str, Any] = {
                "search_size_per_source": 2,
                "search_size_per_page": 2,
                "strict_limit_search_size_per_page": True,
                "disable_print": True,
            }
            if work_dir is not None:
                kwargs["work_dir"] = str(work_dir)
            client = QQMusicClient(**kwargs)
            _install_stereo_only_qq_parser(client)
            _QQ_FALLBACK_CLIENT = client
            return _QQ_FALLBACK_CLIENT
        except Exception:
            return None


def fallback_qq_audio(song: Any, *, work_dir: Any = None, progress: Any = None) -> Any | None:
    """最后兜底：只向 QQ 音乐搜 2 首找可播直链，保留原歌曲 source/identifier（不改变哈希 ID）并写入数据库。"""
    title = _clean_field(getattr(song, "song_name", "") or "")
    singers = _clean_field(getattr(song, "singers", "") or "")
    keyword = f"{title} {singers}".strip()
    if not keyword:
        return None
    client = _get_qq_fallback_client(work_dir=work_dir)
    if client is None:
        return None
    duration_s = int(getattr(song, "duration_s", 0) or 0)
    try:
        assert _QQ_FALLBACK_LOCK is not None
        with _QQ_FALLBACK_LOCK:
            candidates = client.search(
                keyword=keyword,
                num_threadings=2,
                main_process_context=progress,
            ) or []
    except Exception:
        return None

    for cand in candidates[:2]:
        cand_title = _clean_field(getattr(cand, "song_name", "") or "")
        if title and cand_title and _is_unwanted_variant(title, cand_title):
            continue
        url = getattr(cand, "download_url", None)
        ext = str(getattr(cand, "ext", "") or "").lstrip(".").lower()
        if not isinstance(url, str) or not url.startswith("http"):
            continue
        if _is_spatial_or_dolby_url(url):
            continue
        ext = _ext_from_url(url, fallback=ext or "mp3")
        if not is_playable_ext(ext):
            continue
        hdrs = {str(k): str(v) for k, v in dict(getattr(cand, "default_download_headers", None) or {}).items()}
        cookies = dict(getattr(cand, "default_download_cookies", None) or {})
        probe_hdrs = dict(hdrs)
        if cookies:
            probe_hdrs["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
        ok, _ = _probe_audio_url(url, probe_hdrs, duration_s=duration_s, timeout=2.5)
        if not ok:
            continue
        # 保留原歌的 source 与 identifier，保证 Redis / 歌单 / 收藏里的 t<20hex> 歌曲 ID 永不变动
        fields = {
            "source": str(getattr(song, "source", "") or "KuwoMusicClient"),
            "root_source": "QQMusicClient",
            "identifier": str(getattr(song, "identifier", "") or ""),
            "song_name": title or str(getattr(cand, "song_name", "") or ""),
            "singers": singers or str(getattr(cand, "singers", "") or ""),
            "album": str(getattr(song, "album", "") or getattr(cand, "album", "") or ""),
            "ext": ext,
            "duration_s": duration_s or int(getattr(cand, "duration_s", 0) or 0),
            "duration": str(getattr(song, "duration", "") or getattr(cand, "duration", "") or ""),
            "file_size": str(getattr(cand, "file_size", "") or getattr(song, "file_size", "") or ""),
            "file_size_bytes": int(getattr(cand, "file_size_bytes", 0) or 0),
            "cover_url": str(getattr(song, "cover_url", "") or getattr(cand, "cover_url", "") or ""),
            "lyric": getattr(song, "lyric", None) or getattr(cand, "lyric", None),
            "download_url": url,
            "download_url_status": {"ok": True, "ext": ext, "download_url": url},
            "default_download_headers": hdrs,
            "default_download_cookies": cookies,
            "raw_data": dict(getattr(song, "raw_data", None) or {}),
        }
        return _make_song_info(fields)
    return None


def _is_unwanted_variant(orig_title: str, cand_title: str, cand_singers: str = "") -> bool:
    """原歌名/关键词没带翻唱/DJ/伴奏/Live/Explicit 等词时，过滤掉明显是二创/翻唱的候选。"""
    orig_low = orig_title.lower()
    cand_low = cand_title.lower()
    for word in _UNWANTED_VARIANT_WORDS:
        if word in cand_low and word not in orig_low:
            return True
    if cand_singers:
        singers_low = cand_singers.lower()
        for word in ("dj", "remix", "翻唱"):
            if word in singers_low and word not in orig_low:
                return True
    return False


def _get_netease_fallback_client(work_dir: Any = None) -> Any | None:
    """懒加载轻量 NeteaseMusicClient（每次只搜 3 首，仅作酷我/QQ 均无可用音源时的兜底）。"""
    global _NETEASE_FALLBACK_CLIENT, _NETEASE_FALLBACK_LOCK
    import threading

    if _NETEASE_FALLBACK_LOCK is None:
        _NETEASE_FALLBACK_LOCK = threading.Lock()
    with _NETEASE_FALLBACK_LOCK:
        if _NETEASE_FALLBACK_CLIENT is not None:
            return _NETEASE_FALLBACK_CLIENT
        try:
            from musicdl.modules.sources import NeteaseMusicClient

            kwargs: dict[str, Any] = {
                "search_size_per_source": 3,
                "search_size_per_page": 3,
                "strict_limit_search_size_per_page": True,
                "disable_print": True,
            }
            if work_dir is not None:
                kwargs["work_dir"] = str(work_dir)
            client = NeteaseMusicClient(**kwargs)
            _NETEASE_FALLBACK_CLIENT = client
            return _NETEASE_FALLBACK_CLIENT
        except Exception:
            return None


def fallback_netease_audio(song: Any, *, work_dir: Any = None, progress: Any = None) -> Any | None:
    """网易云兜底：搜 3 首找可播非翻唱直链，过滤 VIP 30s 试听与加密格式，保留原 ID 并入库。"""
    title = _clean_field(getattr(song, "song_name", "") or "")
    singers = _clean_field(getattr(song, "singers", "") or "")
    keyword = f"{title} {singers}".strip()
    if not keyword:
        return None
    client = _get_netease_fallback_client(work_dir=work_dir)
    if client is None:
        return None
    duration_s = int(getattr(song, "duration_s", 0) or 0)
    try:
        assert _NETEASE_FALLBACK_LOCK is not None
        with _NETEASE_FALLBACK_LOCK:
            candidates = client.search(
                keyword=keyword,
                num_threadings=2,
                main_process_context=progress,
            ) or []
    except Exception:
        return None

    for cand in candidates[:3]:
        cand_title = _clean_field(getattr(cand, "song_name", "") or "")
        if title and cand_title and _is_unwanted_variant(title, cand_title):
            continue
        url = getattr(cand, "download_url", None)
        if not isinstance(url, str) or not url.startswith("http"):
            continue
        ext = str(getattr(cand, "ext", "") or "").lstrip(".").lower()
        ext = _ext_from_url(url, fallback=ext or "mp3")
        if not is_playable_ext(ext):
            continue
        # 拦截网易云 VIP 30 秒试听片段
        cand_dur = int(getattr(cand, "duration_s", 0) or 0)
        if duration_s >= 60 and 0 < cand_dur < max(45, int(duration_s * 0.5)):
            continue
        hdrs = {str(k): str(v) for k, v in dict(getattr(cand, "default_download_headers", None) or {}).items()}
        cookies = dict(getattr(cand, "default_download_cookies", None) or {})
        probe_hdrs = dict(hdrs)
        if cookies:
            probe_hdrs["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
        ok, _ = _probe_audio_url(url, probe_hdrs, duration_s=duration_s, timeout=2.5)
        if not ok:
            continue
        # 保留原歌的 source 与 identifier，保证 Redis / 歌单 / 收藏里的 t<20hex> 歌曲 ID 永不变动
        fields = {
            "source": str(getattr(song, "source", "") or "KuwoMusicClient"),
            "root_source": "NeteaseMusicClient",
            "identifier": str(getattr(song, "identifier", "") or ""),
            "song_name": title or cand_title,
            "singers": singers or str(getattr(cand, "singers", "") or ""),
            "album": str(getattr(song, "album", "") or getattr(cand, "album", "") or ""),
            "ext": ext,
            "duration_s": duration_s or cand_dur,
            "duration": str(getattr(song, "duration", "") or getattr(cand, "duration", "") or ""),
            "file_size": str(getattr(cand, "file_size", "") or getattr(song, "file_size", "") or ""),
            "file_size_bytes": int(getattr(cand, "file_size_bytes", 0) or 0),
            "cover_url": str(getattr(song, "cover_url", "") or getattr(cand, "cover_url", "") or ""),
            "lyric": getattr(song, "lyric", None) or getattr(cand, "lyric", None),
            "download_url": url,
            "download_url_status": {"ok": True, "ext": ext, "download_url": url},
            "default_download_headers": hdrs,
            "default_download_cookies": cookies,
            "raw_data": dict(getattr(song, "raw_data", None) or {}),
        }
        return _make_song_info(fields)
    return None


def _format_hms(seconds: int) -> str:
    seconds = max(int(seconds), 0)
    hours, rem = divmod(seconds, 3600)
    minutes, secs = divmod(rem, 60)
    return f"{hours:02d}:{minutes:02d}:{secs:02d}"


def _clean_field(value: Any) -> str:
    text = html.unescape(str(value or "")).replace("\xa0", " ")
    return " ".join(text.split())


def _infer_search_ext(row: dict[str, Any]) -> str:
    """从搜索条目里粗略推断音质后缀（真正播放时会以直链实际后缀为准）。"""
    formats = str(row.get("FORMATS") or row.get("MINFO") or row.get("N_MINFO") or "").lower()
    if "flac" in formats:
        return "flac"
    return "mp3"


def _extract_cover(row: dict[str, Any]) -> str:
    for key in ("hts_MVPIC", "albumpic", "pic", "web_albumpic_short"):
        raw = str(row.get(key) or "").strip()
        if not raw:
            continue
        if raw.startswith(("http://", "https://")):
            return raw
        if key == "web_albumpic_short":
            return f"https://img2.kuwo.cn/star/albumcover/{raw.lstrip('/')}"
    return ""


def _ext_from_url(url: str, fallback: str = "mp3") -> str:
    path = urlsplit(url).path
    if "." in path:
        ext = path.rsplit(".", 1)[-1].lower().strip()
        if is_playable_ext(ext):
            return ext
    return fallback if is_playable_ext(fallback) else "mp3"


def _parse_json_lenient(resp: requests.Response) -> dict[str, Any]:
    """酷我搜索接口偶尔返回单引号 JSON，先标准 json.loads，失败再用 musicdl 的 resp2json。"""
    try:
        data = resp.json()
        return data if isinstance(data, dict) else {}
    except ValueError:
        pass
    try:
        from musicdl.modules.utils import resp2json

        data = resp2json(resp)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _make_song_info(fields: dict[str, Any]) -> Any:
    try:
        from musicdl.modules.utils import SongInfo

        return SongInfo(**fields)
    except Exception:
        return SimpleNamespace(**fields)


def fast_search_kuwo(keyword: str, count: int = 30, *, timeout: float = 8.0) -> list[Any]:
    """1 次 HTTP 请求拿整页酷我搜索结果（无锁并发、不预解析直链与歌词）。"""
    params = {
        "vipver": "1",
        "client": "kt",
        "ft": "music",
        "cluster": "0",
        "strategy": "2012",
        "encoding": "utf8",
        "rformat": "json",
        "mobi": "1",
        "issubtitle": "1",
        "show_copyright_off": "1",
        "pn": "0",
        "rn": str(max(int(count), 1)),
        "all": keyword,
    }
    resp = _SESSION.get(
        f"{_KUWO_SEARCH_URL}?{urlencode(params)}",
        headers=_KUWO_SEARCH_HEADERS,
        timeout=timeout,
    )
    resp.raise_for_status()
    data = _parse_json_lenient(resp)
    abslist = data.get("abslist")
    if not isinstance(abslist, list):
        return []

    songs: list[Any] = []
    for row in abslist:
        if not isinstance(row, dict):
            continue
        raw_rid = str(row.get("MUSICRID") or row.get("musicrid") or "").strip()
        song_id = raw_rid.removeprefix("MUSIC_").strip()
        if not song_id:
            continue
        try:
            duration_s = int(float(row.get("DURATION") or row.get("duration") or 0))
        except (TypeError, ValueError):
            duration_s = 0
        ext = _infer_search_ext(row)
        fields = {
            "source": "KuwoMusicClient",
            "root_source": "KuwoMusicClient",
            "identifier": song_id,
            "song_name": _clean_field(row.get("SONGNAME") or row.get("name") or row.get("songName")),
            "singers": _clean_field(row.get("ARTIST") or row.get("artist")),
            "album": _clean_field(row.get("ALBUM") or row.get("album")),
            "ext": ext,
            "duration_s": duration_s,
            "duration": _format_hms(duration_s),
            "file_size": "",
            "file_size_bytes": 0,
            "cover_url": _extract_cover(row),
            "lyric": None,
            "download_url": "",
            "download_url_status": {},
            "default_download_headers": dict(_KUWO_MOBI_HEADERS),
            "default_download_cookies": {},
            "raw_data": {"search": row, "download": {}, "lyric": {}},
        }
        songs.append(_make_song_info(fields))
    return songs


def _is_suspiciously_short(total_bytes: int | None, duration_s: int) -> bool:
    """拦截酷我/第三方接口返回的「登录状态已过期 / VIP 提示音」（约 6 秒、仅几十~两百 KB）。"""
    if not total_bytes or total_bytes <= 0 or duration_s < 45:
        return False
    # 正常 128kbps 音频每秒约 16KB；低于 300KB 或低于每秒 4KB 的一定是短语音提示/错误页
    min_expected = max(300_000, min(duration_s * 4_000, 600_000))
    return total_bytes < min_expected


def _probe_audio_url(
    url: str,
    headers: dict[str, str] | None = None,
    *,
    duration_s: int = 0,
    timeout: float = 4.0,
) -> tuple[bool, int | None]:
    """用 ``Range: bytes=0-63`` 一次同时校验：

    1. 文件头魔数是否为标准未加密音频（拦截酷我加密 `.flac`/`.kwm`、HTML/JSON 错误页）；
    2. 总字节数是否异常偏短（拦截 6 秒「登录状态已过期」等语音提示）。
    """
    req_headers = dict(headers or _KUWO_MOBI_HEADERS)
    req_headers["Range"] = "bytes=0-63"
    try:
        resp = _SESSION.get(url, headers=req_headers, timeout=timeout, stream=True)
        try:
            if resp.status_code not in (200, 206):
                return False, None
            total_bytes: int | None = None
            if resp.status_code == 206:
                cr = resp.headers.get("Content-Range") or ""
                if "/" in cr:
                    total = cr.rsplit("/", 1)[-1].strip()
                    if total.isdigit():
                        total_bytes = int(total)
            else:
                cl = (resp.headers.get("Content-Length") or "").strip()
                if cl.isdigit():
                    total_bytes = int(cl)
            head = b""
            for chunk in resp.iter_content(chunk_size=64):
                head += chunk
                if len(head) >= 64:
                    break
            if head and not is_valid_audio_header(head[:64]):
                return False, total_bytes
            if _is_suspiciously_short(total_bytes, duration_s):
                return False, total_bytes
            return True, total_bytes
        finally:
            resp.close()
    except Exception:
        return True, None


def resolve_kuwo_song(song: Any, source_client: Any = None, *, timeout: float = 3.0) -> Any | None:
    """按 ``song.identifier`` 直接解析单首酷我直链（不重搜、不拉歌词、不抢搜索锁）。"""
    song_id = str(getattr(song, "identifier", "") or "").removeprefix("MUSIC_").strip()
    if not song_id:
        return None
    duration_s = int(getattr(song, "duration_s", 0) or 0)
    try:
        from musicdl.modules.sources.kuwo import KuwoMusicClient, KuwoMusicClientUtils
    except Exception:
        return None

    qualities = getattr(KuwoMusicClient, "MUSIC_QUALITIES", (("flac", "flac"), ("320kmp3", "320kmp3"), ("128kmp3", "128kmp3")))
    for quality in qualities:
        fmt = quality[1] if isinstance(quality, (tuple, list)) and len(quality) > 1 else str(quality)
        query = (
            f"user=0&corp=kuwo&source=kwplayer_ar_5.1.0.0_B_jiakong_vh.apk"
            f"&p2p=1&type=convert_url2&sig=0&format={fmt}&rid={song_id}"
        )
        try:
            encrypted = KuwoMusicClientUtils.encryptquery(query)
            resp = _SESSION.get(
                f"{_KUWO_MOBI_URL}?f=kuwo&q={encrypted}",
                headers=_KUWO_MOBI_HEADERS,
                timeout=timeout,
            )
            resp.raise_for_status()
            match = _URL_RE.search(resp.text or "")
            if not match:
                continue
            url = match.group(0)
            ext = _ext_from_url(url, fallback=str(fmt).lstrip("0123456789k") or "mp3")
            if not is_playable_ext(ext):
                continue
            ok, _total_bytes = _probe_audio_url(
                url, _KUWO_MOBI_HEADERS, duration_s=duration_s, timeout=min(timeout, 2.5)
            )
            if not ok:
                # 加密音频（如酷我加密 flac）或 6 秒「登录状态已过期」提示音，跳过换下一个音质/第三方兜底
                continue
        except Exception:
            continue

        raw_data = dict(getattr(song, "raw_data", None) or {})
        raw_data["download"] = resp.text or ""
        fields = {
            "source": "KuwoMusicClient",
            "root_source": getattr(song, "root_source", None) or "KuwoMusicClient",
            "identifier": song_id,
            "song_name": str(getattr(song, "song_name", "") or ""),
            "singers": str(getattr(song, "singers", "") or ""),
            "album": str(getattr(song, "album", "") or ""),
            "ext": ext,
            "duration_s": int(getattr(song, "duration_s", 0) or 0),
            "duration": str(getattr(song, "duration", "") or ""),
            "file_size": str(getattr(song, "file_size", "") or ""),
            "file_size_bytes": int(getattr(song, "file_size_bytes", 0) or 0),
            "cover_url": str(getattr(song, "cover_url", "") or ""),
            "lyric": getattr(song, "lyric", None),
            "download_url": url,
            "download_url_status": {"ok": True, "ext": ext, "download_url": url},
            "default_download_headers": dict(_KUWO_MOBI_HEADERS),
            "default_download_cookies": {},
            "raw_data": raw_data,
        }
        return _make_song_info(fields)

    # 官方接口没拿到（VIP / 特殊曲目）：先试 musicdl 官方解析，再走第三方兜底（_parsewiththirdpartapis）
    if source_client is not None:
        search_row = dict((getattr(song, "raw_data", None) or {}).get("search") or {})
        search_row.setdefault("MUSICRID", f"MUSIC_{song_id}")
        search_row.setdefault("SONGNAME", str(getattr(song, "song_name", "") or ""))
        search_row.setdefault("ARTIST", str(getattr(song, "singers", "") or ""))
        search_row.setdefault("ALBUM", str(getattr(song, "album", "") or ""))
        search_row.setdefault("DURATION", str(getattr(song, "duration_s", 0) or 0))
        for method_name in ("_parsewithofficialapiv1", "_parsewiththirdpartapis"):
            parser = getattr(source_client, method_name, None)
            if not callable(parser):
                continue
            try:
                resolved = parser(search_result=search_row)
                url = getattr(resolved, "download_url", None)
                if isinstance(url, str) and url.startswith("http") and is_playable_ext(getattr(resolved, "ext", None)):
                    hdrs = dict(getattr(resolved, "default_download_headers", None) or {})
                    ok, _size = _probe_audio_url(url, hdrs, duration_s=duration_s, timeout=4.0)
                    if not ok:
                        continue
                    return resolved
            except Exception:
                continue
    return None


def fetch_kuwo_lyric(song_id: str, *, timeout: float = 5.0) -> str:
    """按需拉取酷我纯文本 LRC（仅 ``/api/lyric?format=text`` 且内存/磁盘都无词时调用）。"""
    song_id = str(song_id or "").removeprefix("MUSIC_").strip()
    if not song_id:
        return ""
    try:
        from musicdl.modules.sources.kuwo import KuwoMusicClientUtils
        from musicdl.modules.utils import cleanlrc

        encoded = KuwoMusicClientUtils.buildlyricsparams(song_id, True)
        resp = _SESSION.get(f"{_KUWO_LYRIC_URL}?{encoded}", headers=_KUWO_SEARCH_HEADERS, timeout=timeout)
        resp.raise_for_status()
        raw = KuwoMusicClientUtils.decodelyrics(resp.content, True)
        return cleanlrc(KuwoMusicClientUtils.convertrawlrc(raw)) or ""
    except Exception:
        return ""
