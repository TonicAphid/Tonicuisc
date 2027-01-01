"""网易云音乐无锁极速搜索 + 按需单曲直链解析。

和 :mod:`kuwo_fast` 对称：搜索阶段只发 1 个无状态 HTTP POST 拿整页结果（~0.25s，
零锁完全并发，``download_url`` 留空延迟到真正点播时再取）；
点播时按 ``identifier``（网易云数字 song id）直接解析可播直链，
过滤加密格式与 VIP 30 秒试听片段。
"""

from __future__ import annotations

import html
import threading
from typing import Any

import requests
from requests.adapters import HTTPAdapter

from ..core.constants import USER_AGENT
from ..core.mime import is_playable_ext
from .kuwo_fast import _ext_from_url, _format_hms, _make_song_info, _probe_audio_url

_NETEASE_CLOUDSEARCH_URL = "https://music.163.com/api/cloudsearch/pc"
_NETEASE_HEADERS = {
    "User-Agent": USER_AGENT,
    "Referer": "https://music.163.com/",
    "Accept": "application/json, text/plain, */*",
}

_SESSION = requests.Session()
_ADAPTER = HTTPAdapter(pool_connections=16, pool_maxsize=32)
_SESSION.mount("http://", _ADAPTER)
_SESSION.mount("https://", _ADAPTER)

_CLIENT_LOCK = threading.Lock()
_CLIENT: Any | None = None


def _clean_text(value: Any) -> str:
    text = html.unescape(str(value or "")).replace("\xa0", " ")
    return " ".join(text.split())


def _get_client(work_dir: Any = None) -> Any | None:
    global _CLIENT
    with _CLIENT_LOCK:
        if _CLIENT is not None:
            return _CLIENT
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
            _CLIENT = NeteaseMusicClient(**kwargs)
            return _CLIENT
        except Exception:
            return None


def fast_search_netease(keyword: str, *, count: int = 15, timeout: float = 4.0) -> list[Any]:
    """无锁极速搜索网易云：1 次 POST 返回整页（含高清封面与准确时长，不预拉直链）。"""
    kw = (keyword or "").strip()
    if not kw or count <= 0:
        return []
    limit = min(max(int(count), 1), 60)
    resp = _SESSION.post(
        _NETEASE_CLOUDSEARCH_URL,
        data={"s": kw, "type": 1, "limit": limit, "offset": 0},
        headers=_NETEASE_HEADERS,
        timeout=timeout,
    )
    resp.raise_for_status()
    payload = resp.json()
    if payload.get("code") != 200:
        return []
    rows = (payload.get("result") or {}).get("songs") or []
    items: list[Any] = []
    for row in rows:
        if not isinstance(row, dict):
            continue
        song_id = row.get("id")
        if not song_id:
            continue
        title = _clean_text(row.get("name"))
        if not title:
            continue
        artists = [
            _clean_text(ar.get("name"))
            for ar in (row.get("ar") or [])
            if isinstance(ar, dict) and ar.get("name")
        ]
        singers = ", ".join(a for a in artists if a)
        album_obj = row.get("al") if isinstance(row.get("al"), dict) else {}
        album = _clean_text(album_obj.get("name"))
        raw_cover = str(album_obj.get("picUrl") or "").strip()
        cover_url = f"{raw_cover}?param=500y500" if raw_cover.startswith("http") else ""
        duration_ms = int(row.get("dt") or 0)
        duration_s = max(duration_ms // 1000, 0)
        items.append(
            _make_song_info(
                {
                    "source": "NeteaseMusicClient",
                    "root_source": "NeteaseMusicClient",
                    "identifier": str(song_id),
                    "song_name": title,
                    "singers": singers,
                    "album": album,
                    "ext": "mp3",
                    "duration_s": duration_s,
                    "duration": _format_hms(duration_s),
                    "file_size": "",
                    "file_size_bytes": 0,
                    "cover_url": cover_url,
                    "lyric": None,
                    "download_url": None,
                    "download_url_status": {"ok": False},
                    "default_download_headers": dict(_NETEASE_HEADERS),
                    "default_download_cookies": {},
                    "raw_data": {"search": row},
                }
            )
        )
    return items


def resolve_netease_song(song: Any, *, work_dir: Any = None, timeout: float = 3.0) -> Any | None:
    """按网易云 song id 直接解析单首可播直链，过滤加密格式与 VIP 30s 试听。"""
    song_id = str(getattr(song, "identifier", "") or "").strip()
    if not song_id.isdigit():
        return None
    client = _get_client(work_dir=work_dir)
    if client is None:
        return None

    raw_data = getattr(song, "raw_data", None)
    search_result = dict(raw_data.get("search") or {}) if isinstance(raw_data, dict) else {}
    if not search_result.get("id"):
        search_result = {
            "id": int(song_id),
            "name": str(getattr(song, "song_name", "") or ""),
            "ar": [{"name": str(getattr(song, "singers", "") or "")}],
            "al": {"name": str(getattr(song, "album", "") or "")},
            "dt": int(getattr(song, "duration_s", 0) or 0) * 1000,
        }

    duration_s = int(getattr(song, "duration_s", 0) or 0)
    cand = None
    try:
        with _CLIENT_LOCK:
            cand = client._parsewithofficialapiv1(search_result)
    except Exception:
        cand = None

    def _accept(candidate: Any) -> Any | None:
        if candidate is None:
            return None
        url = getattr(candidate, "download_url", None)
        if not isinstance(url, str) or not url.startswith("http"):
            return None
        ext = _ext_from_url(url, fallback=str(getattr(candidate, "ext", "") or "mp3").lstrip(".").lower())
        if not is_playable_ext(ext):
            return None
        cand_dur = int(getattr(candidate, "duration_s", 0) or 0)
        if duration_s >= 60 and 0 < cand_dur < max(45, int(duration_s * 0.5)):
            return None
        hdrs = {str(k): str(v) for k, v in dict(getattr(candidate, "default_download_headers", None) or {}).items()}
        if "Referer" not in hdrs and "referer" not in hdrs:
            hdrs["Referer"] = "https://music.163.com/"
        cookies = dict(getattr(candidate, "default_download_cookies", None) or {})
        probe_hdrs = dict(hdrs)
        if cookies:
            probe_hdrs["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
        ok, total_bytes = _probe_audio_url(url, probe_hdrs, duration_s=duration_s, timeout=timeout)
        if not ok:
            return None
        return _make_song_info(
            {
                "source": "NeteaseMusicClient",
                "root_source": "NeteaseMusicClient",
                "identifier": song_id,
                "song_name": str(getattr(song, "song_name", "") or getattr(candidate, "song_name", "") or ""),
                "singers": str(getattr(song, "singers", "") or getattr(candidate, "singers", "") or ""),
                "album": str(getattr(song, "album", "") or getattr(candidate, "album", "") or ""),
                "ext": ext,
                "duration_s": duration_s or cand_dur,
                "duration": str(getattr(song, "duration", "") or getattr(candidate, "duration", "") or ""),
                "file_size": str(getattr(candidate, "file_size", "") or ""),
                "file_size_bytes": int(total_bytes or getattr(candidate, "file_size_bytes", 0) or 0),
                "cover_url": str(getattr(song, "cover_url", "") or getattr(candidate, "cover_url", "") or ""),
                "lyric": getattr(song, "lyric", None) or getattr(candidate, "lyric", None),
                "download_url": url,
                "download_url_status": {"ok": True, "ext": ext, "download_url": url},
                "default_download_headers": hdrs,
                "default_download_cookies": cookies,
                "raw_data": dict(raw_data or {}) if isinstance(raw_data, dict) else {},
            }
        )

    accepted = _accept(cand)
    if accepted is not None:
        return accepted

    # 官方接口拿不到或仅返回 VIP 30s 试听时，再试网易云第三方解析
    try:
        with _CLIENT_LOCK:
            cand2 = client._parsewiththirdpartapis(search_result)
    except Exception:
        cand2 = None
    return _accept(cand2)
