"""音频相关：直链、歌词、播放流（支持 Range）、附件下载。"""

from __future__ import annotations

from typing import Any

import asyncio
import ipaddress
import time
import re
from pathlib import Path
from urllib.parse import quote, urlsplit

import requests
from requests.adapters import HTTPAdapter
from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import (
    FileResponse,
    PlainTextResponse,
    RedirectResponse,
    Response,
    StreamingResponse,
)

from ...services import DownloadFailed, SongNotFound, song_to_item
from ...core.config import SETTINGS
from ...core.mime import mime_of as _mime_of
from ..deps import get_service
from ..throttled_file import throttled_file_response

router = APIRouter()


async def _prepare(item_id: str) -> Path:
    """下载整首并返回本地路径。

    ``ensure_file`` 走的是 musicdl 的阻塞下载，音源挂住时可能一直不返回；
    这里给一个很宽松的上限（默认 30 分钟），至少别让请求永久挂着——
    超时后线程还会继续把文件下完写进缓存，下次点播直接命中。
    """
    try:
        return await asyncio.wait_for(
            asyncio.to_thread(get_service().ensure_file, item_id),
            timeout=SETTINGS.download_timeout,
        )
    except asyncio.TimeoutError:
        raise HTTPException(status_code=504, detail="音源下载超时，请稍后重试")
    except SongNotFound:
        raise HTTPException(status_code=404, detail="歌曲不存在或已过期，请重新搜索")
    except DownloadFailed as exc:
        raise HTTPException(status_code=502, detail=f"音源下载失败: {exc}")


@router.get("/api/url/{item_id:path}")
async def direct_url(item_id: str) -> dict:
    """音源直链：客户端可以直接连 CDN 播放，最快出声。"""
    try:
        return await asyncio.to_thread(get_service().direct_url, item_id)
    except SongNotFound:
        raise HTTPException(status_code=404, detail="歌曲不存在或已过期，请重新搜索")
    except DownloadFailed as exc:
        raise HTTPException(status_code=502, detail=str(exc))


@router.get("/api/lyric/{item_id:path}")
async def lyric(item_id: str, fmt: str = Query("text", alias="format")):
    """歌词。

    * ``format=text``（默认）：音源自带的逐行 LRC（纯文本，老客户端不变）；
    * ``format=enhanced``：结构化逐字时间轴，没查完时返回 ``ready: false``，
      客户端过两秒再问（和封面同一套「有结论才返回」的语义）。
    """
    if fmt in {"enhanced", "json"}:
        service = get_service()
        # 先直查 Redis 歌词缓存：命中直接返回（~1ms），不触发歌曲恢复或音源初始化
        cached = await asyncio.to_thread(service.storage.load_lyrics, item_id)
        if cached is not None:
            return {"format": "enhanced", "ready": False} if cached.get("empty") else cached
        try:
            song = await asyncio.to_thread(service.get_song, item_id, refresh_url=False)
        except SongNotFound:
            raise HTTPException(status_code=404, detail="歌曲不存在或已过期，请重新搜索")
        return await asyncio.to_thread(service.lyrics.enhanced, item_id, song)
    try:
        text = await asyncio.to_thread(get_service().lyric, item_id)
        return PlainTextResponse(text, media_type="text/plain; charset=utf-8")
    except SongNotFound:
        raise HTTPException(status_code=404, detail="歌曲不存在或已过期，请重新搜索")


# 某个 CDN 支不支持 https：测一次就记住（进程内缓存）
# 值是 (是否支持, 记录时间)。失败的结果只缓存几分钟——网络抽风不该让它
# 永远退回中转；成功的结果也要有 TTL，否则 CDN 改了策略会一直按老结论跳。
_HTTPS_HOSTS: dict[str, tuple[bool, float]] = {}

#: 缓存上限。按 host 记，正常只有个位数；给个硬上限防止被构造的域名撑爆内存。
_HTTPS_HOSTS_MAX = 256

# 探测用的 UA：**必须像浏览器**。
# 用 requests 默认的 `python-requests/2.x` 会被不少 CDN 直接 403，
# 于是一律误判成"不支持 https"，白白退回中转（用户看到的还是 200）。
_PROBE_UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
)

_NEGATIVE_TTL = 300.0  # 探测失败（疑似不支持）只记 5 分钟
_POSITIVE_TTL = 24 * 3600.0  # 探通了记一天

_PROBE_SESSION = requests.Session()
_PROBE_ADAPTER = HTTPAdapter(pool_connections=8, pool_maxsize=16)
_PROBE_SESSION.mount("https://", _PROBE_ADAPTER)
_PROBE_SESSION.mount("http://", _PROBE_ADAPTER)


def _host_supports_https(url: str, timeout: float = 6.0) -> bool:
    """这条直链换成 https 能不能通（很多音源只给 http 的直链）。

    浏览器页面是 https 时，302 跳到 http:// 会被当**混合内容**掐掉——
    表现就是媒体请求「已取消」、播放失败。所以必须给 https 版的地址。
    不支持 https 的源就老实中转（同源，浏览器能放）。

    探测要**带浏览器 UA**：用 requests 默认 UA 会被 CDN 403，
    于是永远误判成「不支持」，就再也不会跳 CDN 了。

    ⚠️ 这是个**阻塞**函数，必须在 ``asyncio.to_thread`` 里调。以前直接在协程里
    调它，一次探测能把整个事件循环卡住最多 ``timeout`` 秒——期间所有请求
    （别人的播放、搜索、探活）一起停摆。
    """
    host = urlsplit(url).netloc
    cached = _HTTPS_HOSTS.get(host)
    now = time.monotonic()
    if cached is not None:
        ok, at = cached
        if now - at < (_POSITIVE_TTL if ok else _NEGATIVE_TTL):
            return ok
    ok = False
    try:
        response = _PROBE_SESSION.get(
            url,
            headers={"Range": "bytes=0-0", "User-Agent": _PROBE_UA, "Accept": "*/*"},
            timeout=timeout,
            stream=True,
        )
        ok = response.status_code in (200, 206)
        response.close()
    except Exception:
        ok = False
    if len(_HTTPS_HOSTS) >= _HTTPS_HOSTS_MAX:
        _HTTPS_HOSTS.clear()
    _HTTPS_HOSTS[host] = (ok, now)
    return ok


#: 浏览器自己就会带上的请求头。直链只要求这些时**照样 302**——浏览器会用自己的
#: UA / Accept 去拿，不需要服务端代劳。要是把它们当成「要特殊请求头」，几乎所有
#: 音源都会退回中转，那台只有 3M 出口的机器一个字节都省不下来。
_BROWSER_OWN_HEADERS = {
    "user-agent",
    "accept",
    "accept-language",
    "accept-encoding",
    "range",
    "if-range",
    "connection",
    "keep-alive",
    "cache-control",
    "pragma",
    "dnt",
    "te",
    "upgrade-insecure-requests",
}


async def _try_redirect(
    service: Any, item_id: str, request: Request | None = None
) -> RedirectResponse | None:
    """能直连 CDN 就 302；只有「跳过去一定播不了」才退回中转。

    **不探测直链还活着没有**（``check=False``）。探测是服务端发出的，它失败
    不代表用户的浏览器连不上（音源 CDN 常按 IP / UA 拦机器，家里那台探不动、
    手机却能放）。真放不了时网页播放器会带 ``?relay=1`` 回来，服务器再中转；
    相比之下「宁可误判、一律中转」会让 3M 的出口一直满载。

    仍然要挡的：Cookie / Referer / Authorization 这类**浏览器给媒体请求加不了**
    的头（``<audio>`` 只能带它自己的 UA 和页面 Referer），跳过去只会 403。
    """
    try:
        info = await asyncio.to_thread(service.direct_url, item_id, check=False)
    except Exception:
        return None
    if not isinstance(info, dict):
        return None
    url = str(info.get("url") or "")
    if not url:
        return None
    headers = info.get("headers") or {}
    if isinstance(headers, dict):
        foreign = [
            str(key).strip()
            for key in headers
            if str(key).strip() and str(key).strip().lower() not in _BROWSER_OWN_HEADERS
        ]
        if foreign:
            # 要带 Referer / Cookie 之类：浏览器给媒体请求加不了自定义头，
            # 跳过去只会 403，只能中转。
            return None

    # 页面在 https 上时，302 的目标也得是 https（否则浏览器按混合内容掐掉）
    if request is not None and url.startswith("http://"):
        proto = (request.headers.get("x-forwarded-proto") or request.url.scheme or "").lower()
        if proto == "https":
            https_url = "https://" + url[len("http://") :]
            # 探测是阻塞的（最多几秒），**必须**丢到线程池里：直接在协程里调
            # 会把整个事件循环卡住，别人的流和搜索一起停。
            if await asyncio.to_thread(_host_supports_https, https_url):
                url = https_url
            else:
                # 这台 CDN 没有 https：跳过去浏览器也放不了，只能中转
                return None

    return RedirectResponse(
        url,
        status_code=302,
        # 直链带过期时间：别让浏览器 / 中间层把这次跳转记下来，否则到期后永远拿不到新链接
        headers={"X-Tonicuisc-Stream": "redirect", "Cache-Control": "no-store"},
    )


def _prefers_cache(request: Request) -> bool:
    """这次请求要不要优先发本地文件（而不是 302 到 CDN）。

    默认否：3M 出口的机器上让 CDN 扛流量才是正解。只有服务端配了
    ``TONICUISC_CACHE_FIRST=1``，或者反向代理明确传来私网 ``X-Forwarded-For``
    （局域网浏览器），才改走本地文件。注意不能拿 ``request.client.host``
    判断——Caddy 就在本机，所有公网请求看起来都是 127.0.0.1。
    """
    if SETTINGS.cache_first:
        return True
    if not SETTINGS.trust_proxy:
        return False
    forwarded = request.headers.get("x-forwarded-for")
    if not forwarded:
        return False
    try:
        addr = ipaddress.ip_address(forwarded.split(",")[0].strip())
    except ValueError:
        return False
    return addr.is_private or addr.is_loopback


def _range_start(header: str | None) -> int | None:
    """取 ``Range: bytes=N-`` 的起点；``N == 0`` 当没带。

    播放器几乎每个请求都会带 ``Range``，第一次放歌带的是 ``bytes=0-``（就是「整段」）。
    只有从中间开始（用户拖了进度条 / 点了某句歌词）才是真的「跳转」。
    """
    if not header or not header.startswith("bytes="):
        return None
    spec = header[len("bytes=") :].split(",")[0].strip()
    start = spec.partition("-")[0].strip()
    if not start.isdigit():
        return None
    value = int(start)
    return value if value > 0 else None


@router.get("/api/stream/{item_id:path}")
async def stream(
    item_id: str,
    request: Request,
    relay: bool = Query(False),
    cache: bool = Query(False, description="true = 本地有整首时优先发文件，不走 302"),
):
    """播放流。三种情况，按优先级：

    1. **能直连**：``302`` 直接跳到音源 CDN——客户端（浏览器 / mpv）跟着跳过去
       自己下，**一个字节都不经过这台机器**。哪怕本地已经缓存过这首歌也照样跳：
       那台服务器只有 3M 带宽，能跳就绝不从自己口出。
       唯一的例外：本地已缓存整首、而直链已经过期（见 ``is_url_stale``），
       这时跳过去只会让播放器先失败一次，直接发文件。
    2. **已缓存 + 跳不了**（直链要 Referer/Cookie、或解析不出来）：
       ``FileResponse`` 直发本地文件（Range 自动 206）。
    3. **都没辙**：边从音源拉边播，同时写入缓存；下次就是第 2 条了。

    ``?relay=1``：**跳过 302，直接走 2/3**。网页播放器直连 CDN 失败（链接过期 /
    那台 CDN 不认浏览器）时带这个参数回来，避免「再跳一次还是同一个坏链接」的死循环。

    ``?cache=1``：本地有整首时**跳过 302，直接发文件**。120Mbps / 局域网部署可用；
    3M 出口别开（除非客户端显式要求），否则一个文件就能把出口占满。

    ⚠️ 用 302 不用 301：直链带过期时间，301 会被浏览器/代理无限缓存，
    到期后再也拿不到新链接（表现就是「能放几天然后永远放不了」）。

    未缓存时的跳转：把客户端的 ``Range`` 原样透给音源，直接从中途开始拉（206）。
    """
    service = get_service()
    try:
        # 先看一眼本地有没有整首（顺带把 legacy 文件搬到稳定缓存路径）。
        # 这一步很便宜（内存 + 一次 stat），放在跳转之前是为了下面那条判断。
        path = await asyncio.to_thread(service.cached_file, item_id)

        # 能 302 就 302（缓存命中也跳）：CDN 扛流量，3M 的口一个字节都不出。
        # 两个例外：① 直链已过期且本地有整首；② 客户端/部署环境明确要求缓存优先。
        stale = path is not None and await asyncio.to_thread(service.is_url_stale, item_id)
        prefer_cache = path is not None and (cache or _prefers_cache(request))
        if not relay and not stale and not prefer_cache:
            redirect = await _try_redirect(service, item_id, request)
            if redirect is not None:
                # 302 不经过服务端，这一遍不会落缓存；配置允许时后台补一份，
                # 下次点播就能直接命中。默认关，3M 出口不受影响。
                if path is None:
                    service.cache_played_async(item_id)
                return redirect

        upstream = None
        if path is None:
            range_header = request.headers.get("range")
            start = _range_start(range_header)
            upstream = await asyncio.to_thread(
                service.open_upstream,
                item_id,
                range_header=range_header if start else None,
            )
            response, target, temp_path = upstream
            # 音源认了 Range（206）就**一律透传、绝不写缓存**：这段是从中间开始的，
            # 拼进缓存文件会把字节错位。
            #
            # 注意这里不再要求必须有 ``Content-Range``：有些 CDN / 中转回 206 却
            # 不带这个头，旧代码在这种情况下会掉进下面的 relay 分支，把「从第 N
            # 字节开始的后半段」当成整首 replace 进缓存——那首歌从此永久坏掉。
            if start and getattr(response, "status_code", 200) == 206:
                headers = {"Accept-Ranges": "bytes", "X-Tonicuisc-Stream": "relay"}
                content_range = str(response.headers.get("content-range") or "")
                if content_range:
                    headers["Content-Range"] = content_range
                length = str(response.headers.get("content-length") or "")
                if length.isdigit():
                    headers["Content-Length"] = length
                return StreamingResponse(
                    service.forward(response),
                    status_code=206,
                    media_type=_mime_of(target),
                    headers=headers,
                )
    except SongNotFound:
        raise HTTPException(status_code=404, detail="歌曲不存在或已过期，请重新搜索")
    except DownloadFailed as exc:
        raise HTTPException(status_code=502, detail=f"音源下载失败: {exc}")

    if upstream is not None:
        response, target, temp_path = upstream
        # 必须告诉播放器「这个流可以按字节跳」。以前这里写的是 ``Accept-Ranges: none``，
        # 浏览器据此认定整段不可跳，拖动 / 点击进度条时直接从头重来（表现就是「回到 0」）。
        # 顺带把 Content-Length 透出去：知道总长度，浏览器才敢发 Range 来跳。
        headers = {"Accept-Ranges": "bytes", "X-Tonicuisc-Stream": "relay"}
        length = response.headers.get("content-length")
        if length and str(length).isdigit():
            headers["Content-Length"] = str(length)
        return StreamingResponse(
            service.relay(response, target, temp_path),
            media_type=_mime_of(target),
            headers=headers,
        )

    size = 0
    try:
        size = path.stat().st_size
    except OSError:
        # 文件刚被缓存清理掉：当作过期，让客户端重新搜索，而不是 500
        raise HTTPException(status_code=404, detail="歌曲不存在或已过期，请重新搜索")
    if size <= 0:
        raise HTTPException(status_code=404, detail="缓存文件为空，请重新搜索")
    media_type = _mime_of(path)
    # 已缓存：**直接 FileResponse**。
    #
    # 它自己处理 Range（带 Range 请求时返回 206 + Content-Range），并且用
    # anyio 的文件发送把数据交出去——比 Python 逐块 read + StreamingResponse
    # 快得多。服务器只有 3M 带宽，逐块转发正是"走服务器中转老慢了"的根源：
    # 同样的字节数，Python 一块块读再写 socket 会额外吃满 CPU 和连接缓冲。
    # 播放流本身不限速，直接用 FileResponse 保证起播和拖动响应
    return FileResponse(
        path,
        media_type=media_type,
        headers={
            "Accept-Ranges": "bytes",
            # 标明这条流是从哪来的：redirect / cache / relay
            "X-Tonicuisc-Stream": "cache",
        },
    )


@router.get("/api/download/{item_id:path}")
async def download(item_id: str, request: Request) -> Response:
    path = await _prepare(item_id)
    try:
        song = await asyncio.to_thread(get_service().get_song, item_id, refresh_url=False)
        item = song_to_item(song)
        filename = f"{item['name']} - {item['singers']}.{item['ext']}"
    except SongNotFound:
        filename = path.name
    except Exception:  # 从 Redis 重建的对象缺字段时，别让整个下载 500
        filename = path.name
    # ascii 那半边只能留安全字符：\r \n " ; 都是 ASCII，留着会把响应头截断/注入
    stem = Path(filename).stem.encode("ascii", "ignore").decode()
    stem = re.sub(r'[\r\n";\\]', " ", stem).strip(" .-_")
    ascii_name = f"{stem}{path.suffix}" if any(ch.isalnum() for ch in stem) else f"tonicuisc{path.suffix}"
    disposition = f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{quote(filename)}"
    rate_bytes = max(SETTINGS.cache_rate_limit_mb, 0.0) * 1024 * 1024
    return throttled_file_response(
        path,
        request,
        media_type=_mime_of(path),
        headers={"Content-Disposition": disposition},
        rate_bytes=rate_bytes,
    )
