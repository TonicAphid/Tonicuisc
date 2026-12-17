"""QQ 封面匹配判断与容错的单元测试（纯函数 / 假 HTTP，不联网）。"""

from __future__ import annotations

import pytest

from tonicuisc_server.services import qqmusic
from tonicuisc_server.services.qqmusic import CoverLookupError, _is_same_song


def _song(title: str, *singers: str, mid: str = "album123") -> dict:
    return {"songname": title, "singer": [{"name": name} for name in singers], "albummid": mid}


class _Resp:
    """够 requests 用的最小响应对象。"""

    def __init__(self, text: str = "", status_code: int = 200) -> None:
        self.text = text
        self.status_code = status_code

    def raise_for_status(self) -> None:
        if self.status_code >= 400:
            raise RuntimeError(f"{self.status_code} Server Error")


_GOOD = (
    '{"code":0,"data":{"song":{"list":['
    '{"songname":"晴天","singer":[{"name":"周杰伦"}],"albummid":"004Z8Ihr0JIu5s"}'
    "]}}}"
)
_COVER = "https://y.gtimg.cn/music/photo_new/T002R500x500M000004Z8Ihr0JIu5s.jpg"


@pytest.fixture(autouse=True)
def _fresh_qq_state():
    """熔断和 LRU 都是模块级状态，别让上一条用例影响下一条。"""
    qqmusic.reset_circuit()
    qqmusic._album_mid.cache_clear()
    yield
    qqmusic.reset_circuit()
    qqmusic._album_mid.cache_clear()


# ------------------------------------------------------------------ 匹配规则
def test_exact_match() -> None:
    assert _is_same_song(_song("天地龙鳞", "王力宏"), "天地龙鳞", "王力宏")


def test_ignores_case_space_and_punctuation() -> None:
    assert _is_same_song(_song("Hello, World!", "Adele"), "hello world", "adele")


def test_accepts_title_with_suffix() -> None:
    assert _is_same_song(_song("天地龙鳞 (Live)", "王力宏"), "天地龙鳞", "王力宏")
    assert _is_same_song(_song("天地龙鳞", "王力宏"), "天地龙鳞（听歌版）", "王力宏")


def test_rejects_short_fragment() -> None:
    # 搜「不存在的歌名xyzabc」时 QQ 会返回 XY&Z，不能认
    assert not _is_same_song(_song("XY&Z", "松本梨香"), "不存在的歌名xyzabc", "无")
    assert not _is_same_song(_song("P.XyZ (漂向宇宙尽头)", "鹿晗"), "不存在的歌名xyzabc", "无")


def test_rejects_wrong_singer() -> None:
    assert not _is_same_song(_song("晴天", "周杰伦"), "晴天", "五月天")


def test_accepts_when_singer_has_suffix() -> None:
    assert _is_same_song(_song("莫问归期", "蒋雪儿Snow.J"), "莫问归期", "蒋雪儿")


def test_without_singer_only_title_counts() -> None:
    assert _is_same_song(_song("晴天", "周杰伦"), "晴天", "")
    assert not _is_same_song(_song("晴天", "周杰伦"), "阴天", "")


def test_empty_title_is_rejected() -> None:
    assert not _is_same_song(_song("", "周杰伦"), "", "周杰伦")


# ------------------------------------------------------------------ 上游容错
def test_uses_other_edge_when_first_one_500s(monkeypatch) -> None:
    """c.y.qq.com 返回 500 时换 c6.y.qq.com，同一次查询就该拿到封面。"""
    seen: list[str] = []

    def fake_get(url: str, **kwargs) -> _Resp:
        seen.append(url)
        if "c.y.qq.com" in url:
            return _Resp("Internal Server Error", status_code=500)
        return _Resp(_GOOD)

    monkeypatch.setattr(qqmusic.requests, "get", fake_get)
    assert qqmusic.search_cover("晴天", "周杰伦", 1.0) == _COVER
    assert any("c6.y.qq.com" in url for url in seen), "第一台 500 后必须换节点"


def test_remembers_working_edge(monkeypatch) -> None:
    """一台挂了、另一台能用之后，下一首不该再先撞挂的那台。"""
    seen: list[str] = []

    def fake_get(url: str, **kwargs) -> _Resp:
        seen.append(url)
        if "c.y.qq.com" in url:
            return _Resp("Internal Server Error", status_code=500)
        return _Resp(_GOOD)

    monkeypatch.setattr(qqmusic.requests, "get", fake_get)
    qqmusic.search_cover("晴天", "周杰伦", 1.0)
    seen.clear()
    qqmusic.search_cover("夜曲", "周杰伦", 1.0)
    assert seen and "c6.y.qq.com" in seen[0], "上次成功的节点要优先"


def test_html_200_is_failure_not_no_cover(monkeypatch) -> None:
    """QQ 限流时会给 200 + 一页 HTML；这必须算失败，不能记成「查过、没有」。"""
    seen: list[str] = []

    def fake_get(url: str, **kwargs) -> _Resp:
        seen.append(url)
        return _Resp("<html>请求过于频繁，请稍后再试</html>")

    monkeypatch.setattr(qqmusic.requests, "get", fake_get)
    with pytest.raises(CoverLookupError):
        qqmusic.search_cover("夜曲", "周杰伦", 1.0)
    assert len(seen) == len(qqmusic.SEARCH_HOSTS), "两台节点都试过才算失败"


def test_error_code_is_failure(monkeypatch) -> None:
    monkeypatch.setattr(
        qqmusic.requests, "get", lambda url, **kwargs: _Resp('{"code":-1,"data":{}}')
    )
    with pytest.raises(CoverLookupError):
        qqmusic.search_cover("七里香", "周杰伦", 1.0)


def test_broken_shape_is_failure(monkeypatch) -> None:
    """JSON 正常但结构不对（没有 data.song）也算失败，不能当成「没有这首歌」。"""
    for body in ('{"code":0}', '{"code":0,"data":{}}', '{"code":0,"data":{"song":null}}'):
        monkeypatch.setattr(qqmusic.requests, "get", lambda url, **kwargs: _Resp(body))
        with pytest.raises(CoverLookupError):
            qqmusic.search_cover("八度空间", "周杰伦", 1.0)


def test_circuit_opens_and_fails_fast(monkeypatch) -> None:
    """连续失败到阈值后熔断：直接抛错，不再打上游，也别拖住 /api/covers。"""
    calls: list[str] = []

    def down(url: str, **kwargs) -> _Resp:
        calls.append(url)
        raise ConnectionError("down")

    monkeypatch.setattr(qqmusic.requests, "get", down)
    for index in range(qqmusic.FAILURE_THRESHOLD // len(qqmusic.SEARCH_HOSTS) + 1):
        with pytest.raises(CoverLookupError):
            qqmusic.search_cover(f"不存在的歌{index}", "测试歌手", 1.0)
    assert qqmusic.cache_info()["circuit_open"] is True

    calls.clear()
    with pytest.raises(CoverLookupError):
        qqmusic.search_cover("熔断期间的新歌", "测试歌手", 1.0)
    assert calls == [], "熔断期间不许再发请求"


def test_success_resets_circuit(monkeypatch) -> None:
    failures = {"left": 1}

    def fake_get(url: str, **kwargs) -> _Resp:
        if failures["left"] > 0:
            failures["left"] -= 1
            return _Resp("Internal Server Error", status_code=500)
        return _Resp(_GOOD)

    monkeypatch.setattr(qqmusic.requests, "get", fake_get)
    assert qqmusic.search_cover("晴天", "周杰伦", 1.0) == _COVER
    assert qqmusic.cache_info()["failures"] == 0
    assert qqmusic.cache_info()["circuit_open"] is False


def test_empty_query_does_not_hit_network(monkeypatch) -> None:
    def boom(*args, **kwargs):
        raise AssertionError("空查询不该联网")

    monkeypatch.setattr(qqmusic.requests, "get", boom)
    assert qqmusic.search_cover("", "") is None
