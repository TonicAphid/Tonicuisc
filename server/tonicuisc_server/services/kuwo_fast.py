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
from ..core.mime import is_playable_ext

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


def resolve_kuwo_song(song: Any, source_client: Any = None, *, timeout: float = 6.0) -> Any | None:
    """按 ``song.identifier`` 直接解析单首酷我直链（不重搜、不拉歌词、不抢搜索锁）。"""
    song_id = str(getattr(song, "identifier", "") or "").removeprefix("MUSIC_").strip()
    if not song_id:
        return None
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

    # 官方接口没拿到（VIP / 特殊曲目）：退回 source_client 的解析（含第三方兜底）
    if source_client is not None and hasattr(source_client, "_parsewithofficialapiv1"):
        search_row = dict((getattr(song, "raw_data", None) or {}).get("search") or {})
        search_row.setdefault("MUSICRID", f"MUSIC_{song_id}")
        search_row.setdefault("SONGNAME", str(getattr(song, "song_name", "") or ""))
        search_row.setdefault("ARTIST", str(getattr(song, "singers", "") or ""))
        search_row.setdefault("ALBUM", str(getattr(song, "album", "") or ""))
        search_row.setdefault("DURATION", str(getattr(song, "duration_s", 0) or 0))
        try:
            resolved = source_client._parsewithofficialapiv1(search_result=search_row)
            url = getattr(resolved, "download_url", None)
            if isinstance(url, str) and url.startswith("http") and is_playable_ext(getattr(resolved, "ext", None)):
                return resolved
        except Exception:
            pass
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
