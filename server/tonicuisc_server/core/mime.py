"""后缀 → MIME 及音频格式/文件头校验。

播放流、缓存直发、搜索过滤和落盘前校验共用同一份白名单，避免加密格式
（如 ``.mflac`` / ``.mgg`` / ``.kwm`` / ``.ncm``）或 403 HTML 错误页混进缓存。
"""

from __future__ import annotations

from pathlib import Path

from .constants import AUDIO_SUFFIXES

MIME_TYPES = {
    "mp3": "audio/mpeg",
    "flac": "audio/flac",
    "m4a": "audio/mp4",
    "aac": "audio/aac",
    "wav": "audio/wav",
    "ogg": "audio/ogg",
    "ape": "audio/x-ape",
    "wma": "audio/x-ms-wma",
    "wv": "audio/x-wavpack",
    "tta": "audio/x-tta",
}


def mime_of(path: Path) -> str:
    return MIME_TYPES.get(path.suffix.lstrip(".").lower(), "application/octet-stream")


def is_playable_ext(ext: str | None) -> bool:
    """判断后缀是否在可播放标准音频白名单内（拦截 .mflac/.mgg/.kwm/.ncm 等加密格式）。"""
    cleaned = str(ext or "").strip().lstrip(".").lower()
    if not cleaned:
        return False
    return f".{cleaned}" in AUDIO_SUFFIXES


def is_valid_audio_header(head: bytes) -> bool:
    """根据前部魔数字节判断是否为标准未加密音频（拦截 QMCv2 加密文件、HTML/JSON 错误页等）。"""
    if len(head) < 4:
        return False
    # 1. 标准容器 / 帧头直检
    if head.startswith(b"fLaC"):  # FLAC
        return True
    if head.startswith(b"ID3"):  # MP3 (ID3v2)
        return True
    if head[0] == 0xFF and (head[1] & 0xE0) == 0xE0:  # MP3 / ADTS AAC 帧同步
        return True
    if len(head) >= 8 and head[4:8] == b"ftyp":  # M4A / MP4 / ALAC
        return True
    if head.startswith(b"OggS"):  # OGG / Opus / Vorbis
        return True
    if len(head) >= 12 and head.startswith(b"RIFF") and head[8:12] == b"WAVE":  # WAV
        return True
    if head.startswith(b"MAC "):  # APE
        return True
    if head.startswith(b"\x30\x26\xB2\x75\x8E\x66\xCF\x11"):  # WMA / ASF
        return True
    if head.startswith(b"wvpk"):  # WavPack
        return True
    if head.startswith(b"TTA1"):  # TTA
        return True
    if len(head) >= 12 and head.startswith(b"FORM") and head[8:12] in (b"AIFF", b"AIFC"):  # AIFF
        return True
    if head.startswith(b"\x1A\x45\xDF\xA3"):  # Matroska / WebM
        return True

    # 2. 兼容极少数带前导 0x00 填充的裸 MP3/FLAC
    trimmed = head.lstrip(b"\x00")
    if len(trimmed) >= 4 and trimmed is not head:
        if trimmed.startswith((b"ID3", b"fLaC")):
            return True
        if trimmed[0] == 0xFF and (trimmed[1] & 0xE0) == 0xE0:
            return True
    return False


def is_valid_audio_bytes(path: Path) -> bool:
    """读取文件前 64 字节校验是否为合法未加密音频（不限制临时文件后缀，如 .part）。"""
    try:
        with path.open("rb") as fp:
            head = fp.read(64)
    except OSError:
        return False
    return is_valid_audio_header(head)


def is_valid_audio_file(path: Path) -> bool:
    """同时校验后缀在白名单内且文件头为合法未加密音频。"""
    if path.suffix.lower() not in AUDIO_SUFFIXES:
        return False
    return is_valid_audio_bytes(path)
