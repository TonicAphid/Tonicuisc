"""对外的歌曲 id。

以前 id 就是 ``Source:identifier``（``KuwoMusicClient:3536269``）：音源名和源内
编号直接暴露在 URL 里，得 ``%3A`` 转义，还跟 musicdl 的内部命名绑死——换个音源
客户端，所有存下来的 id 就都成了废纸。

现在对外统一成一个哈希，路由信息（源 + 源内编号）只留在服务端：

* :func:`public_song_id` —— 生成对外的 id，``t`` + 20 位十六进制（80 bit，
  撞的概率可以忽略，又比完整 sha1 短一半）；
* :func:`resolve_song_id` —— 兼容层：老 id（带冒号）折算成新 id，新 id 原样返回。
  客户端持久化队列、历史记录里还有老 id，读的时候都得先过这一步。

放在 ``core`` 而不是 ``services``：``storage`` 层也要用它，而 ``storage`` 不能
反向依赖 ``services``（会绕成环）。
"""

from __future__ import annotations

import hashlib
from typing import Any

#: 对外 id 的前缀。带上它一眼能看出「这是首歌的 id」，也避免纯数字 id 被误认成别的
#: 编号；以后要区分其他实体（歌单、用户）也好扩展。
PREFIX = "t"

#: 哈希保留多少位十六进制。
_DIGEST_CHARS = 20


def public_song_id(source: Any, identifier: Any) -> str:
    """``(音源, 源内编号)`` → 对外 id。同一对输入永远得到同一个 id。"""
    raw = f"{source}:{identifier}".encode("utf-8")
    return PREFIX + hashlib.sha1(raw).hexdigest()[:_DIGEST_CHARS]


def legacy_parts(item_id: str) -> tuple[str, str] | None:
    """``KuwoMusicClient:3536269`` → ``(音源, 源内编号)``；不是老格式返回 ``None``。

    新 id 里没有冒号，所以不会误判；空片段也算不合法，免得把 ``":123"`` 这种脏数据
    折成一个来历不明的哈希。
    """
    source, sep, identifier = (item_id or "").partition(":")
    if not sep or not source or not identifier:
        return None
    return source, identifier


def resolve_song_id(item_id: str) -> str:
    """把老 id 折算成新 id；已经是新 id（或压根不认识的字符串）原样返回。

    做成幂等的：它会在 ``_song_key`` 这类每次读写都要走的地方被调用，
    不能再额外查一次表。
    """
    parts = legacy_parts(item_id)
    return public_song_id(*parts) if parts else item_id
