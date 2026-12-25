"""限速器的实例与重置（单进程内存实现，重启即清零）。"""

from __future__ import annotations

from ..auth import FailedLoginGuard, SlidingWindowLimiter

#: 每个来源每分钟最多提交 30 次 /login
login_limiter = SlidingWindowLimiter(limit=30, window=60)
#: 每 IP 每分钟最多发起 30 次设备码
device_start_limiter = SlidingWindowLimiter(limit=30, window=60)
#: 同一 IP + 用户名 5 分钟内错 5 次就锁（密码、恢复码共用）
failed_login_guard = FailedLoginGuard(limit=5, window=300)
#: 同一台设备每分钟最多上报多少次收听。
#: 客户端是「切歌 / 暂停时上报一次」，正常远低于这个数；不封顶的话，
#: 一条循环脚本就能把热歌榜刷成任意形状。
listen_limiter = SlidingWindowLimiter(limit=60, window=60)
#: 每 IP 每分钟最多尝试 20 次手动粘贴 API Key 登录（防止穿透缓存刷 Redis）
manual_session_limiter = SlidingWindowLimiter(limit=20, window=60)


def reset_limiters() -> None:
    """测试用：清空所有限速计数。"""
    login_limiter.reset()
    device_start_limiter.reset()
    failed_login_guard.limiter.reset()
    listen_limiter.reset()
    manual_session_limiter.reset()
