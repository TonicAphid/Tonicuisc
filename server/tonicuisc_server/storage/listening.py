"""听歌时长：全局热门 + 个人热力图（GitHub 那种格子）。

设计要点：

* 全局只记两个 zset：``listen:hot``（按**秒数**累加，代表"听得最多"）和
  ``listen:plays``（次数，代表"最常用"）。推荐取交集不取并集，避免"点一次就上榜"。
* 个人按天记 hash：``listen:user:<uid>:day`` 的 field 是 ``YYYYMMDD``，
  热力图直接读它，不用另建表。
* 所有写入都是 ``HINCRBY`` / ``ZINCRBY`` —— 天然幂等、并发安全，不需要锁。

单次上报有上限（见 :attr:`MAX_SECONDS_PER_REPORT`）：客户端传个天文数字就能把榜单刷烂，
这种防御必须在服务端做，不能指望客户端老实。

榜单本身也会**封顶**（:attr:`HOT_KEEP`）：zset 只增不减的话，任何一首被上报过的
歌名都会永远留在里面，Redis 内存一路涨。
"""

from __future__ import annotations

import time

from ..core.song_ids import resolve_song_id

#: 全局榜单各留多少首（超出按分数淘汰最低的）
HOT_KEEP = 2000
#: 个人「最常听的歌」留多少首
USER_SONGS_KEEP = 500
#: 同一个 (账户, 歌) 在这个窗口内的重复上报算重试，只认一次
REPORT_DEDUPE_SECONDS = 2.0
#: 去重表的容量上限
_DEDUPE_MAX = 4096


class ListeningMixin:
    #: 单次上报最多认 6 小时（一首歌不可能更长）
    MAX_SECONDS_PER_REPORT = 6 * 3600

    #: 热力图保留多少天（再老的格子不再展示，也不主动删）
    HEATMAP_DAYS = 365

    # ---------------------------------------------------------------- keys
    def _listen_hot_key(self) -> str:
        return self._k("listen", "hot")

    def _listen_plays_key(self) -> str:
        return self._k("listen", "plays")

    def _listen_day_key(self, user_id: str) -> str:
        return self._k("listen", "user", user_id, "day")

    def _listen_song_key(self, user_id: str) -> str:
        return self._k("listen", "user", user_id, "songs")

    def _listen_total_key(self, user_id: str) -> str:
        return self._k("listen", "user", user_id, "total")

    # ---------------------------------------------------------------- 写入
    def record_listen(self, user_id: str, song_id: str, seconds: int) -> int:
        """记一次收听：全局榜单 + 个人按天/按歌/总计。返回真正记下的秒数。

        返回 0 有两种含义：秒数不合法，或者**这次是重试**（短时间内同一首歌已经
        报过一次）。客户端拿 ``recorded`` 判断要不要重发。
        """
        try:
            value = int(seconds)
        except (TypeError, ValueError):
            return 0
        if value <= 0 or not song_id:
            return 0
        song_id = resolve_song_id(song_id)  # 榜单只认哈希 id，老 id 的收听要累加到同一首上
        value = min(value, self.MAX_SECONDS_PER_REPORT)
        if self._is_duplicate_report(user_id, song_id, value):
            return 0
        day = time.strftime("%Y%m%d")
        hot, plays = self._listen_hot_key(), self._listen_plays_key()
        songs = self._listen_song_key(user_id)
        pipe = self.client.pipeline(transaction=False)
        pipe.zincrby(hot, value, song_id)
        pipe.zincrby(plays, 1, song_id)
        pipe.hincrby(self._listen_day_key(user_id), day, value)
        pipe.zincrby(songs, value, song_id)
        pipe.incrby(self._listen_total_key(user_id), value)
        # 榜单封顶：只留分数最高的那些，别让「上报过的每一首歌」永久占内存
        pipe.zremrangebyrank(hot, 0, -(HOT_KEEP + 1))
        pipe.zremrangebyrank(plays, 0, -(HOT_KEEP + 1))
        pipe.zremrangebyrank(songs, 0, -(USER_SONGS_KEEP + 1))
        pipe.execute()
        return value

    def _is_duplicate_report(self, user_id: str, song_id: str, seconds: int) -> bool:
        """两秒内**一模一样**的重复上报当作重试（网络重发 / 客户端切歌抖动）。

        去重键带上秒数：``(歌, 90)`` 之后再来一次 ``(歌, 30)`` 是"补报/更正"，
        该累加；只有 payload 完全相同才可能是同一条请求被重发。
        进程内表，带容量上限：只防毫秒~秒级的重复，不需要跨重启。
        """
        now = time.time()
        key = (user_id, song_id, int(seconds))
        with self._listen_dedupe_lock:
            seen = self._listen_dedupe.get(key)
            if seen is not None and now - seen < REPORT_DEDUPE_SECONDS:
                return True
            if len(self._listen_dedupe) >= _DEDUPE_MAX:
                cutoff = now - REPORT_DEDUPE_SECONDS
                for stale in [k for k, ts in self._listen_dedupe.items() if ts < cutoff]:
                    self._listen_dedupe.pop(stale, None)
                if len(self._listen_dedupe) >= _DEDUPE_MAX:
                    self._listen_dedupe.clear()
            self._listen_dedupe[key] = now
        return False

    # ---------------------------------------------------------------- 读取
    def hot_song_ids(self, limit: int = 60) -> list[str]:
        """全局"听得最多"的歌（按累计秒数倒序）。"""
        if limit <= 0:
            return []
        return list(self.client.zrevrange(self._listen_hot_key(), 0, limit - 1))

    def listen_seconds_of(self, song_ids: list[str]) -> dict[str, int]:
        if not song_ids:
            return {}
        pipe = self.client.pipeline(transaction=False)
        for song_id in song_ids:
            pipe.zscore(self._listen_hot_key(), song_id)
        return {
            song_id: int(float(score or 0))
            for song_id, score in zip(song_ids, pipe.execute())
        }

    def play_counts_of(self, song_ids: list[str]) -> dict[str, int]:
        if not song_ids:
            return {}
        pipe = self.client.pipeline(transaction=False)
        for song_id in song_ids:
            pipe.zscore(self._listen_plays_key(), song_id)
        return {
            song_id: int(float(score or 0))
            for song_id, score in zip(song_ids, pipe.execute())
        }

    def user_heatmap(self, user_id: str, days: int = HEATMAP_DAYS) -> dict[str, int]:
        """``{'20261115': 1832, ...}``，只返回最近 ``days`` 天。"""
        raw = self.client.hgetall(self._listen_day_key(user_id)) or {}
        cutoff = time.strftime("%Y%m%d", time.localtime(time.time() - days * 86400))
        out: dict[str, int] = {}
        for day, value in raw.items():
            key = day if isinstance(day, str) else day.decode()
            if key >= cutoff:
                out[key] = int(float(value))
        return dict(sorted(out.items()))

    def user_listen_total(self, user_id: str) -> int:
        raw = self.client.get(self._listen_total_key(user_id))
        return int(float(raw or 0))

    def user_top_songs(self, user_id: str, limit: int = 10) -> list[tuple[str, int]]:
        if limit <= 0:
            return []
        rows = self.client.zrevrange(
            self._listen_song_key(user_id), 0, limit - 1, withscores=True
        )
        return [(song_id, int(float(score))) for song_id, score in rows]
