"""限速发送本地缓存文件（支持 ``Range`` / ``206`` / ``HEAD`` / ``416``）。

直接用 ``FileResponse`` 会按磁盘和网卡极限全速发包，拉一首 40MB+ 的无损会把上行带宽
瞬间拉满、拖垮其它接口和正在播的流。这里按配置（默认 ``4 MB/s``）平滑吐出分块；
``rate_bytes <= 0`` 时退回原生 ``FileResponse``。
"""

from __future__ import annotations

import asyncio
import time
from collections.abc import AsyncIterator
from pathlib import Path

from fastapi import Request
from fastapi.responses import FileResponse, Response, StreamingResponse

#: 单块大小：64 KB，既减少系统调用次数，又能把发送波形压平（4 MB/s 下约 15ms 一块）。
CHUNK_SIZE = 64 * 1024


def parse_range(header: str | None, size: int) -> tuple[int, int] | None | str:
    """解析单个 ``Range: bytes=...``。

    返回值：
    - ``None``：没带 Range（或格式不是 bytes=），走全量 200；
    - ``"malformed"``：Range 语法畸形，应回 400（与 Starlette FileResponse 一致）；
    - ``"unsatisfiable"``：Range 语法合法但越界，应回 416；
    - ``(start, end)``：闭区间 ``[start, end]``，回 206。
    """
    if not header:
        return None
    value = header.strip()
    if not value.lower().startswith("bytes="):
        return None
    spec = value[6:].split(",", 1)[0].strip()
    if "-" not in spec:
        return "malformed"
    start_str, _, end_str = spec.partition("-")
    start_str = start_str.strip()
    end_str = end_str.strip()

    if not start_str and not end_str:
        return "malformed"
    if not start_str:
        # bytes=-N：末尾 N 字节
        if not end_str.isdigit():
            return "malformed"
        suffix = int(end_str)
        if suffix <= 0 or size <= 0:
            return "unsatisfiable"
        start = max(size - suffix, 0)
        return start, size - 1

    if not start_str.isdigit():
        return "malformed"
    start = int(start_str)
    if end_str and not end_str.isdigit():
        return "malformed"
    if size <= 0 or start >= size:
        return "unsatisfiable"
    if not end_str:
        return start, size - 1
    end = min(int(end_str), size - 1)
    if end < start:
        return "unsatisfiable"
    return start, end


async def _stream_range(
    path: Path,
    start: int,
    length: int,
    rate_bytes: float,
    chunk_size: int = CHUNK_SIZE,
) -> AsyncIterator[bytes]:
    remaining = length
    sent = 0
    started = time.monotonic()

    def _read_next(fp, count: int) -> bytes:
        return fp.read(count)

    fp = await asyncio.to_thread(path.open, "rb")
    try:
        if start > 0:
            await asyncio.to_thread(fp.seek, start)
        while remaining > 0:
            chunk = await asyncio.to_thread(_read_next, fp, min(chunk_size, remaining))
            if not chunk:
                break
            remaining -= len(chunk)
            sent += len(chunk)
            # 首块直接吐出，保证起播和 206 探测零延迟；从后续块开始按速率节流
            if rate_bytes > 0 and sent > len(chunk):
                expected = sent / rate_bytes
                actual = time.monotonic() - started
                if expected > actual:
                    await asyncio.sleep(expected - actual)
            yield chunk
    finally:
        await asyncio.to_thread(fp.close)


def throttled_file_response(
    path: Path,
    request: Request | None,
    *,
    media_type: str,
    headers: dict[str, str] | None = None,
    rate_bytes: float,
) -> Response:
    """带限速的本地文件响应；``rate_bytes <= 0`` 时退回 ``FileResponse``。"""
    merged_headers = dict(headers or {})
    merged_headers.setdefault("Accept-Ranges", "bytes")

    if rate_bytes <= 0 or request is None:
        return FileResponse(path, media_type=media_type, headers=merged_headers)

    size = path.stat().st_size
    parsed = parse_range(request.headers.get("range"), size)
    if parsed == "malformed":
        return Response(status_code=400, headers=merged_headers)
    if parsed == "unsatisfiable":
        return Response(
            status_code=416,
            headers={**merged_headers, "Content-Range": f"bytes */{size}"},
        )

    if parsed is None:
        status_code = 200
        start = 0
        length = size
    else:
        status_code = 206
        start, end = parsed
        length = end - start + 1
        merged_headers["Content-Range"] = f"bytes {start}-{end}/{size}"

    merged_headers["Content-Length"] = str(length)
    if request.method == "HEAD":
        return Response(status_code=status_code, media_type=media_type, headers=merged_headers)

    return StreamingResponse(
        _stream_range(path, start, length, rate_bytes),
        status_code=status_code,
        media_type=media_type,
        headers=merged_headers,
    )
