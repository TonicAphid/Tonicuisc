"""按 key 复用锁的小工具。

进程里有两处「每个 item / 每个关键词一把锁」的需求（下载、搜索）。直接在字典里
``setdefault`` 会让字典只增不减——跑上几天，几万个关键词 / 歌名就都躺在内存里。
这里给一个上限，超了就把**当前没人持有**的锁清掉再插新的。

清锁的竞态为什么可以接受：只清 ``locked() is False`` 的，也就是这一瞬间没有人
持有它；就算刚好有线程刚拿到引用还没 acquire，最坏结果是从此多出第二把锁，
两条路各走各的（下载是幂等写、搜索是幂等请求），不会丢数据也不会写坏文件。
"""

from __future__ import annotations

import threading
from typing import Any

#: 每张锁表最多留多少把
MAX_LOCKS = 512


def bounded_lock(
    mapping: dict[Any, threading.Lock],
    guard: threading.Lock,
    key: Any,
    *,
    max_entries: int = MAX_LOCKS,
) -> threading.Lock:
    """取 ``key`` 对应的锁，必要时先清掉一批闲置锁。"""
    with guard:
        lock = mapping.get(key)
        if lock is not None:
            return lock
        if len(mapping) >= max_entries:
            for stale_key, stale_lock in list(mapping.items()):
                if len(mapping) < max_entries:
                    break
                if not stale_lock.locked():
                    mapping.pop(stale_key, None)
        lock = threading.Lock()
        mapping[key] = lock
        return lock
