"""进程内的轻量事件：设备记录一变，就通知关心它的人。

为什么需要：``AuthManager.verify`` 会把「key → 设备」的结果在内存里缓存几秒
（一次校验是 3 次 Redis 往返，而拖动进度条会连着发很多 Range 请求）。可是
**吊销必须立刻生效**——谁改了设备记录（``storage.devices``），就得顺手喊一声，
让缓存把那条清掉。

订阅用**弱引用**保存：``AuthManager`` 被回收（测试里每个用例都会新建）时自动
摘掉，不会越积越多。回调在锁外执行，避免订阅者回调时再拿锁造成死锁。
"""

from __future__ import annotations

import threading
import weakref
from collections.abc import Callable

_subscribers: list[weakref.WeakMethod] = []
_lock = threading.Lock()


def subscribe(callback: Callable[[str | None], None]) -> None:
    """订阅「设备记录变了」。``callback(device_id)``，``None`` 表示全清。"""
    try:
        ref = weakref.WeakMethod(callback)  # type: ignore[arg-type]
    except TypeError:  # 普通函数（没有绑定对象）：用强引用兜底
        raise TypeError("subscribe() 需要一个绑定方法（便于自动回收）") from None
    with _lock:
        _subscribers.append(ref)


def clear_subscribers() -> None:
    """测试用：摘掉所有订阅。"""
    with _lock:
        _subscribers.clear()


def device_changed(device_id: str | None = None) -> None:
    """喊一声「这台设备（或全部）的记录变了」。异常一律吞掉，不能让通知影响写操作。"""
    with _lock:
        live: list[weakref.WeakMethod] = []
        callbacks: list[Callable[[str | None], None]] = []
        for ref in list(_subscribers):
            callback = ref()
            if callback is None:
                continue  # 订阅者已被回收
            live.append(ref)
            callbacks.append(callback)
        _subscribers[:] = live
    for callback in callbacks:
        try:
            callback(device_id)
        except Exception:
            continue


__all__ = ["subscribe", "clear_subscribers", "device_changed"]
