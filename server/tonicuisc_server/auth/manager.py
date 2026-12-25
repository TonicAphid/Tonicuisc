"""``AuthManager``：账户 + 设备码登录 + key 校验的组合门面。

对外保持老 API（``register`` / ``start_device_request`` / ``verify`` …），
内部把职责交给 :class:`~tonicuisc_server.auth.accounts.AccountService` 与
:class:`~tonicuisc_server.auth.device_flow.DeviceFlow`——调用方不需要知道它们的存在。
"""

from __future__ import annotations

import threading
import time
from typing import Any

from ..core import events
from ..core.config import SETTINGS
from ..core.constants import TOUCH_INTERVAL_SECONDS
from ..storage import Storage
from .accounts import AccountService
from .device_flow import DeviceFlow
from .tokens import hash_key

#: 校验结果在进程内缓存多久（秒）。
#:
#: 每个 ``/api`` 请求都要验 key，而一次校验是 3 次 Redis 往返（反查哈希 → 设备
#: 记录 → 用户名）。浏览网页时一次翻页就是好几个请求，拖动进度条更是每段一个
#: Range 请求，这些全都在重复查同一条记录。
#:
#: 给得很短（5 秒）是刻意的：吊销 / 删除设备必须**立刻**生效的路径（``DELETE
#: /api/devices/xxx``）会显式调 :meth:`AuthManager.forget` 清掉，这里只是兜底，
#: 保证别的进程（比如 CLI）改了数据后最多 5 秒也会跟上。
VERIFY_CACHE_TTL = 5.0


class AuthManager:
    def __init__(self, storage: Storage, ttl: int | None = None, enabled: bool | None = None) -> None:
        self.storage = storage
        #: 设备码（登录请求）有效期
        self.ttl = SETTINGS.device_code_ttl if ttl is None else ttl
        self.enabled = SETTINGS.auth_enabled if enabled is None else enabled
        self.accounts = AccountService(storage)
        self.devices = DeviceFlow(storage, self.ttl)
        #: key 哈希 → (设备记录, 过期时间)；见 :data:`VERIFY_CACHE_TTL`
        self._verified: dict[str, tuple[dict[str, Any], float]] = {}
        self._verified_lock = threading.Lock()
        # 设备记录被改（吊销 / 删除 / 换 key）时把缓存清掉，保证立刻生效
        events.subscribe(self._on_device_changed)

    def _on_device_changed(self, device_id: str | None = None) -> None:
        self.forget(device_id=device_id)

    # ------------------------------------------------------------------ 账户
    def register(self, username: str, password: str) -> dict[str, Any] | None:
        return self.accounts.register(username, password)

    def authenticate(self, username: str, password: str) -> dict[str, Any] | None:
        return self.accounts.authenticate(username, password)

    def users(self) -> list[dict[str, Any]]:
        return self.accounts.users()

    def set_password(self, username: str, new_password: str) -> dict[str, Any] | None:
        return self.accounts.set_password(username, new_password)

    def issue_recovery_code(self, username: str) -> str | None:
        return self.accounts.issue_recovery_code(username)

    def reset_password(
        self, username: str, recovery_code: str, new_password: str
    ) -> tuple[dict[str, Any], str] | None:
        return self.accounts.reset_password(username, recovery_code, new_password)

    # ------------------------------------------------------------- 设备码流程
    def start_device_request(
        self,
        user_code: str,
        poll_secret: str,
        device_name: str,
        device_id: str = "",
    ) -> dict[str, Any] | None:
        return self.devices.start(user_code, poll_secret, device_name, device_id)

    def request_status(self, user_code: str, poll_secret: str) -> dict[str, Any]:
        return self.devices.request_status(user_code, poll_secret)

    def approve(self, user_code: str, user_id: str, device_name: str | None = None) -> bool:
        ok = self.devices.approve(user_code, user_id, device_name)
        if ok:
            # 批准时会新建 / 复用设备记录（复用时旧 key 作废），缓存必须跟着失效
            self.forget()
        return ok

    def deny(self, user_code: str) -> bool:
        return self.devices.deny(user_code)

    def pending_request(self, user_code: str) -> dict[str, Any] | None:
        return self.devices.pending_request(user_code)

    # ------------------------------------------------------------------ 校验
    def verify_cached(self, api_key: str | None) -> dict[str, Any] | None:
        """纯内存快路径：命中 5 秒校验缓存直接返回，不触碰 Redis，可在事件循环同步调用。"""
        if not api_key:
            return None
        key_hash = hash_key(api_key)
        now = time.monotonic()
        with self._verified_lock:
            hit = self._verified.get(key_hash)
        if hit is not None and hit[1] > now:
            return dict(hit[0])
        return None

    def verify(self, api_key: str | None) -> dict[str, Any] | None:
        """校验设备 key；顺带刷新 ``last_seen``。

        ``last_seen`` **节流写**：每个请求都写一次的话，翻一屏列表就是几十次 Redis 写，
        而「最后使用时间」精确到秒没有任何意义。冷却期内直接跳过写入。

        校验结果本身也做几秒的进程内缓存（见 :data:`VERIFY_CACHE_TTL`）：
        一次校验是 3 次 Redis 往返，而拖动进度条时会连着发很多个 Range 请求。
        """
        if not api_key:
            return None
        cached = self.verify_cached(api_key)
        if cached is not None:
            return cached
        key_hash = hash_key(api_key)
        now = time.monotonic()

        device = self.storage.find_device_by_hash(key_hash)
        if device is None or device.get("revoked"):
            return None
        now_wall = time.time()
        if now_wall - float(device.get("last_seen") or 0.0) >= TOUCH_INTERVAL_SECONDS:
            self.storage.touch_device(str(device["id"]))
        with self._verified_lock:
            if len(self._verified) > 512:  # 别让缓存自己变成内存问题
                self._verified.clear()
            self._verified[key_hash] = (dict(device), now + VERIFY_CACHE_TTL)
        return device

    def forget(self, api_key: str | None = None, device_id: str | None = None) -> None:
        """让缓存立刻失效：吊销 / 删除设备、换 key 之后都要调。

        两样都不给 = 全清（数据被外部改过时用）。
        """
        with self._verified_lock:
            if api_key is None and device_id is None:
                self._verified.clear()
                return
            if api_key is not None:
                self._verified.pop(hash_key(api_key), None)
            if device_id is not None:
                for key_hash, (device, _) in list(self._verified.items()):
                    if str(device.get("id") or "") == str(device_id):
                        self._verified.pop(key_hash, None)
