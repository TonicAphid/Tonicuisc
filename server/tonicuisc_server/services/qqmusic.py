"""用 QQ 音乐补封面。

咪咕 / 酷我给的封面经常是小图或者糊的，QQ 音乐的专辑封面更"正统"。
这里只查封面：用「歌名 + 歌手」搜一下 QQ 音乐，拿 albummid 拼出 500x500 的图。

两层提速：

* **LRU 记忆**：``(歌名, 歌手)`` → albummid。同一首歌、同一批歌重复查直接命中，不再联网；
* **命中 albummid 就直接拼 URL**，一次搜索搞定，不用再发第二次请求。

网络失败**不写缓存**（下次还会重试），只有「确实没有」才会被记住：

* 查不到 / 对不上 → 返回 ``None``，调用方据此写 ``''``（查过、没有）；
* 网络失败 / 接口报错 → 抛 :class:`CoverLookupError`，调用方**不写缓存**，
  下次还会重试。要是把失败也记成「查过没有」，这首歌就永远只剩糊的原图了。

容错（QQ 的搜索接口偶尔会整段抽风：HTTP 500，或者 200 却返回一页限流 HTML）：

* **两个边缘节点**：``c.y.qq.com`` 失败就换 ``c6.y.qq.com``，成功过的节点记住优先用；
* **200 + HTML / code != 0 也算失败**：以前解析不出 JSON 会返回 ``{}``，被当成
  「确实没有」写进缓存，这首歌就永远换不上封面了；
* **熔断**：连续失败 ``FAILURE_THRESHOLD`` 次就暂停 ``COOLDOWN_S`` 秒，期间直接抛错。
  既不拖住 ``/api/covers``（以前 QQ 挂的时候要干等 20 多秒），也不继续捅已经出问题的接口。
"""

from __future__ import annotations

import json
import re
import threading
import time
from functools import lru_cache
from typing import Any

import requests
from requests.adapters import HTTPAdapter

from ..core.config import SETTINGS
from ..core.logging import timing_log

#: QQ 搜索接口有两个边缘节点，内容一样，一个抽风就换另一个。
SEARCH_HOSTS = ("c.y.qq.com", "c6.y.qq.com")
SEARCH_PATH = "/soso/fcgi-bin/client_search_cp"
COVER_TEMPLATE = "https://y.gtimg.cn/music/photo_new/T002R500x500M000{}.jpg"

#: 连续这么多次请求失败就熔断，避免把 /api/covers 拖到二十几秒、也避免继续打挂掉的上游。
FAILURE_THRESHOLD = 6
COOLDOWN_S = 45.0


class CoverLookupError(RuntimeError):
    """查 QQ 封面时网络/接口出错（区别于「确实没有这首歌的封面」）。"""


HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    ),
    "Referer": "https://y.qq.com/",
    "Accept": "application/json, text/plain, */*",
}

_NORMALIZE_RE = re.compile(r"[^0-9a-z\u4e00-\u9fff]+")

# 熔断状态：连续失败计数 + 暂停到什么时候。封面线程池里会有 8 个线程同时进来，得加锁。
_state_lock = threading.Lock()
_consecutive_failures = 0
_circuit_open_until = 0.0
#: 上次成功过的节点下标；下次先试它，省得每次都先撞那台坏的。
_preferred_host = 0


def _normalize(text: str) -> str:
    """只留字母数字和汉字，方便做「像不像同一首」的判断。"""
    return _NORMALIZE_RE.sub("", (text or "").lower())


def cover_url_for_album(album_mid: str | None) -> str | None:
    """有了 albummid 就直接拼封面地址，不需要再请求一次。"""
    mid = str(album_mid or "").strip()
    return COVER_TEMPLATE.format(mid) if mid else None


def _parse_json(text: str) -> dict[str, Any]:
    """QQ 的接口有时候返回 JSONP，包一层处理。"""
    body = (text or "").strip()
    if not body.startswith("{"):
        start, end = body.find("("), body.rfind(")")
        if start != -1 and end > start:
            body = body[start + 1 : end]
    try:
        data = json.loads(body)
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def _is_same_song(song: dict[str, Any], title: str, artists: str) -> bool:
    """QQ 搜不到时会返回「最接近」的结果，得自己判断是不是同一首。

    歌名要**相等**，或者短的那个（至少 4 个字）被长的包含；
    另外歌手也得对得上——不然搜「不存在的歌名xyzabc」会被 XY&Z 这种短名字骗到。
    """
    got_title = _normalize(str(song.get("songname") or ""))
    got_singers = _normalize(
        "".join(str(singer.get("name") or "") for singer in (song.get("singer") or []) if isinstance(singer, dict))
    )
    want_title, want_singers = _normalize(title), _normalize(artists)

    if not want_title or not got_title:
        return False
    if want_title == got_title:
        title_ok = True
    else:
        shorter, longer = sorted((want_title, got_title), key=len)
        title_ok = len(shorter) >= 4 and shorter in longer
    if not title_ok:
        return False

    if not want_singers:
        return True  # 没给歌手，只能靠歌名
    if not got_singers:
        return False  # 我给了歌手、QQ 结果却没歌手字段：对不上，不能放行
    return want_singers in got_singers or got_singers in want_singers


def _host_order() -> tuple[str, ...]:
    """按「上次成功过的节点优先」排一遍要试的节点。"""
    start = _preferred_host
    return tuple(SEARCH_HOSTS[(start + i) % len(SEARCH_HOSTS)] for i in range(len(SEARCH_HOSTS)))


def _circuit_wait() -> float:
    """熔断还剩几秒（0 = 正常，可以发请求）。"""
    with _state_lock:
        return max(_circuit_open_until - time.monotonic(), 0.0)


def _record_failure() -> None:
    global _consecutive_failures, _circuit_open_until
    opened = 0
    with _state_lock:
        _consecutive_failures += 1
        # 已经熔断就别把暂停时间一直往后推了
        if _consecutive_failures >= FAILURE_THRESHOLD and time.monotonic() >= _circuit_open_until:
            _circuit_open_until = time.monotonic() + COOLDOWN_S
            opened = _consecutive_failures
    if opened:
        timing_log(
            f"QQ 封面接口连续失败 {opened} 次，暂停 {COOLDOWN_S:.0f}s"
            "（期间不写缓存，恢复后自动重试）"
        )


def _record_success(host: str) -> None:
    global _consecutive_failures, _circuit_open_until, _preferred_host
    with _state_lock:
        recovered = _circuit_open_until > time.monotonic()
        _consecutive_failures = 0
        _circuit_open_until = 0.0
        _preferred_host = SEARCH_HOSTS.index(host)
    if recovered:
        timing_log("QQ 封面接口已恢复，继续查询")


_HTTP_SESSION: requests.Session | None = None
_HTTP_SESSION_LOCK = threading.Lock()


def _http_session() -> requests.Session:
    """复用连接池，避免 QQ 封面 8 路并发时每次重新做 TCP + TLS 握手。"""
    global _HTTP_SESSION
    if _HTTP_SESSION is not None:
        return _HTTP_SESSION
    with _HTTP_SESSION_LOCK:
        if _HTTP_SESSION is None:
            session = requests.Session()
            adapter = HTTPAdapter(pool_connections=16, pool_maxsize=32)
            session.mount("https://", adapter)
            session.mount("http://", adapter)
            _HTTP_SESSION = session
    return _HTTP_SESSION


def _search_payload(host: str, keyword: str, timeout: float) -> dict[str, Any]:
    """向一个节点发一次搜索。任何「不像正常响应」的情况都当失败往外抛。

    关键：**不能把异常响应当成「没有这首歌」**——调用方会把 None 记成空串，
    一旦落库这首歌就再也不查了。HTTP 200 但返回限流 HTML 的情况真的出现过。
    """
    try:
        resp = _http_session().get(
            f"https://{host}{SEARCH_PATH}",
            params={"w": keyword, "format": "json", "n": 3, "p": 1, "cr": 1, "t": 0, "aggr": 1, "catZhida": 1},
            headers=HEADERS,
            timeout=timeout,
        )
        resp.raise_for_status()
    except Exception:
        _record_failure()
        raise

    payload = _parse_json(resp.text)
    if not payload:
        _record_failure()
        raise CoverLookupError(f"{host} 返回的不是 JSON（可能被限流）")
    code = payload.get("code")
    if code not in (0, None):
        _record_failure()
        raise CoverLookupError(f"{host} 返回 code={code!r}")
    data = payload.get("data")
    if not isinstance(data, dict) or not isinstance(data.get("song"), dict):
        _record_failure()
        raise CoverLookupError(f"{host} 返回缺少 data.song")

    _record_success(host)
    return payload


@lru_cache(maxsize=SETTINGS.qq_cover_cache_size)
def _album_mid(title: str, artists: str, timeout: float = 6.0) -> str | None:
    """查一次 QQ 拿 albummid。网络异常直接往外抛，让调用方决定不缓存。"""
    keyword = " ".join(part for part in (title, artists) if part)
    errors: list[str] = []
    for host in _host_order():
        wait = _circuit_wait()
        if wait > 0:
            raise CoverLookupError(f"QQ 封面接口刚连续失败，{wait:.0f}s 后再试")
        try:
            payload = _search_payload(host, keyword, timeout)
        except Exception as exc:
            errors.append(f"{host}: {exc}")
            continue
        break
    else:
        raise CoverLookupError("；".join(errors) or "QQ 没有返回内容")

    songs = payload["data"]["song"].get("list") or []
    for song in songs[:3]:
        if not isinstance(song, dict) or not _is_same_song(song, title, artists):
            continue
        mid = str(song.get("albummid") or "").strip()
        if mid:
            return mid
    return None  # 确实没有 → 会被记住


def search_cover(title: str, artists: str = "", timeout: float = 6.0) -> str | None:
    """按歌名 + 歌手找 QQ 音乐的专辑封面。

    找不到或对不上返回 ``None``（可以放心记成「查过、没有」）；
    网络/接口失败抛 :class:`CoverLookupError`（**不许**记成「没有」）。
    """
    title, artists = (title or "").strip(), (artists or "").strip()
    if not title and not artists:
        return None
    try:
        mid = _album_mid(title, artists, timeout)
    except Exception as exc:
        raise CoverLookupError(f"QQ 封面查询失败: {exc}") from exc
    return cover_url_for_album(mid)


def cache_info() -> dict[str, Any]:
    """给测速 / 排查用：LRU 命中情况 + 熔断状态。"""
    info = _album_mid.cache_info()
    return {
        "hits": info.hits,
        "misses": info.misses,
        "size": info.currsize,
        "failures": _consecutive_failures,
        "circuit_open": _circuit_wait() > 0,
    }


def reset_circuit() -> None:
    """测试 / 手工排查用：把熔断状态清干净。"""
    global _consecutive_failures, _circuit_open_until, _preferred_host
    with _state_lock:
        _consecutive_failures = 0
        _circuit_open_until = 0.0
        _preferred_host = 0


def clear_cache() -> None:
    _album_mid.cache_clear()
    reset_circuit()
