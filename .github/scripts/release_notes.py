#!/usr/bin/env python3
"""自动写 Release 说明。

由 build.yml 的 release job 调用：读 git 历史 + dist/ 里的构建产物，
拼出一份带分类更新、下载表格、安装步骤的 Markdown 说明（写进 notes.md 交给 `gh release`）。

只依赖 git 和标准库。所有输入走环境变量，方便在 workflow 里传：

    VERSION      版本号（构建时间，例如 2026.1206.2202）
    BUILD        构建号（第几次构建，例如 65）
    BUILD_TIME   构建时间（人类可读，例如 2026-12-06 22:02）
    TAG          Release 标签（默认 vVERSION）
    PREV_TAG     上一个 Release 标签（可为空，空则用全部历史）
    SHA_SHORT    提交短哈希
    RUN_NUMBER   Actions 运行编号
    RUN_ID       Actions 运行 ID（拼运行链接用）
    REPO         owner/name
    DIST_DIR     产物目录（默认 dist）
    OUT          输出文件（默认 release-notes.md）
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

# 分类顺序 = 显示顺序；同一个提交只会进第一个命中的分类。
GROUPS: list[tuple[str, list[str]]] = [
    ("✨ 新增", ["feat", "feature", "add", "新增", "增加", "添加", "支持", "接入", "实现", "上线", "加"]),
    ("🛠 修复", ["fix", "bug", "hotfix", "修复", "修正", "纠正", "解决", "恢复", "回退"]),
    ("⚡ 优化", ["perf", "optimi", "优化", "加速", "提升", "改进", "调整", "重构", "简化", "瘦身", "降噪"]),
    ("🎵 播放 / 歌词", ["播放", "歌词", "队列", "音频", "缓存", "player", "lyric", "audio", "音量", "音质"]),
    ("🎨 界面 / 体验", ["ui", "ux", "界面", "样式", "视觉", "设计", "动画", "交互", "布局", "字体", "配色", "图标"]),
    ("🧱 构建 / CI", ["ci", "build", "workflow", "action", "release", "deploy", "构建", "发布", "版本", "依赖", "bump"]),
    ("📄 文档", ["doc", "readme", "文档", "注释", "说明"]),
]
OTHER_GROUP = "📦 其他"

# 版本提交（v0.5.3 / 0.5.3 这种纯标题）：标题没信息量，
# 但如果提交说明（body）写了变更，就用 body 第一行当标题。
VERSION_SUBJECT = re.compile(r"^v?\d+\.\d+(\.\d+)?([\s-].*)?$", re.IGNORECASE)

PLATFORM_ORDER = {
    "macOS": 0,
    "Windows x64": 1,
    "Windows ARM64": 2,
    "iOS / iPhone": 3,
    "iPadOS / iPad": 4,
    "Android": 5,
    "其他": 9,
}


def env(name: str, default: str = "") -> str:
    return os.environ.get(name, default).strip()


def run_git(*args: str) -> str:
    try:
        return subprocess.run(
            ["git", *args],
            check=True,
            capture_output=True,
            text=True,
            # git 输出是 UTF-8：Windows 上 text=True 默认 GBK，提交说明里的中文会直接炸
            encoding="utf-8",
            errors="replace",
        ).stdout
    except (subprocess.CalledProcessError, FileNotFoundError):
        return ""


def first_line(text: str) -> str:
    for line in text.splitlines():
        line = line.strip().lstrip("-*•").strip()
        if line:
            return line
    return ""


def collect_commits(prev_tag: str) -> list[dict[str, str]]:
    """取提交列表（跳过 merge）。返回 [{hash, subject, body}]，顺序：旧 → 新。"""
    rng = f"{prev_tag}..HEAD" if prev_tag else "HEAD"
    raw = run_git("log", "--no-merges", "--reverse", "--format=%h%x1f%s%x1f%b%x1e", rng)
    commits: list[dict[str, str]] = []
    for record in raw.split("\x1e"):
        record = record.strip("\n")
        if not record:
            continue
        parts = record.split("\x1f")
        if len(parts) < 3:
            continue
        commits.append(
            {
                "hash": parts[0].strip(),
                "subject": parts[1].strip(),
                "body": parts[2].strip(),
            }
        )
    return commits


def matches(subject: str, keyword: str) -> bool:
    lowered = subject.lower()
    if keyword.isascii():
        return re.search(rf"(?<![a-z]){re.escape(keyword)}(?![a-z])", lowered) is not None
    return keyword in subject


def classify(text: str) -> str:
    for title, keywords in GROUPS:
        if any(matches(text, keyword) for keyword in keywords):
            return title
    return OTHER_GROUP


def changelog_title(commit: dict[str, str]) -> str | None:
    """这个提交在「本次更新」里显示成什么；None = 不值得列。"""
    subject = commit["subject"]
    if VERSION_SUBJECT.match(subject):
        headline = first_line(commit["body"])
        return headline or None
    return subject or None


def human_size(path: Path) -> str:
    size = float(path.stat().st_size)
    for unit in ("B", "KB", "MB", "GB"):
        if size < 1024 or unit == "GB":
            return f"{size:.0f} {unit}" if unit == "B" else f"{size:.1f} {unit}"
        size /= 1024
    return f"{size:.1f} GB"


def describe_asset(name: str) -> tuple[str, str, str]:
    """产物文件名 → (平台, 类型/说明, 徽标)。"""
    lowered = name.lower()
    if lowered.startswith("tonicuisc-macos") and lowered.endswith(".dmg"):
        return ("macOS", "Intel + Apple Silicon 通用包，ad-hoc 签名", "DMG")
    if "windows-x64-setup" in lowered:
        return ("Windows x64", "安装包（推荐）", "EXE · NSIS")
    if "windows-x64-portable" in lowered:
        return ("Windows x64", "免安装便携版", "EXE")
    if "windows-arm64-setup" in lowered:
        return ("Windows ARM64", "安装包（推荐）", "EXE · NSIS")
    if "windows-arm64-portable" in lowered:
        return ("Windows ARM64", "免安装便携版", "EXE")
    if "ipados" in lowered and lowered.endswith(".ipa"):
        return ("iPadOS / iPad", "未签名 ipa，需要自己签名", "IPA")
    if "android" in lowered and lowered.endswith(".apk"):
        return ("Android", "自签名 APK，可直接安装（需允许「安装未知来源应用」）", "APK")
    if "ios" in lowered and lowered.endswith(".ipa"):
        return ("iOS / iPhone", "未签名 ipa，需要自己签名", "IPA")
    return ("其他", "见文件名", Path(name).suffix.lstrip(".").upper() or "文件")


def collect_assets(dist_dir: Path) -> list[dict[str, str]]:
    if not dist_dir.is_dir():
        return []
    assets = []
    for path in sorted(p for p in dist_dir.iterdir() if p.is_file()):
        platform, note, badge = describe_asset(path.name)
        assets.append(
            {
                "name": path.name,
                "platform": platform,
                "note": note,
                "badge": badge,
                "size": human_size(path),
                "order": PLATFORM_ORDER.get(platform, 9),
            }
        )
    assets.sort(key=lambda asset: (asset["order"], asset["name"]))
    return assets


def build_notes() -> str:
    version = env("VERSION") or "unknown"
    build = env("BUILD") or "unknown"
    build_time = env("BUILD_TIME") or "unknown"
    tag = env("TAG") or f"v{version}"
    prev_tag = env("PREV_TAG")
    sha_short = env("SHA_SHORT") or run_git("rev-parse", "--short", "HEAD").strip() or "unknown"
    run_number = env("RUN_NUMBER") or "0"
    run_id = env("RUN_ID")
    repo = env("REPO") or env("GITHUB_REPOSITORY") or "TonicAphid/Tonicuisc"
    dist_dir = Path(env("DIST_DIR") or "dist")
    out = Path(env("OUT") or "release-notes.md")

    commits = collect_commits(prev_tag)
    assets = collect_assets(dist_dir)
    lines: list[str] = []

    # ---- 头部 ----
    meta = [
        f"编译时间 **{build_time}**（UTC+8）",
        f"第 {build} 次构建",
        f"提交 `{sha_short}`",
    ]
    if run_id:
        meta.append(f"[Actions 运行 #{run_number}](https://github.com/{repo}/actions/runs/{run_id})")
    lines.append(f"# Tonicuisc {version}")
    lines.append("")
    lines.append("> " + " · ".join(meta))
    lines.append("")
    if prev_tag:
        lines.append(
            f"> 相对上一个版本 [`{prev_tag}`](https://github.com/{repo}/releases/tag/{prev_tag})"
            f" 共 **{len(commits)}** 个提交。"
        )
    else:
        lines.append("> 仓库的第一份构建产物。")
    lines.append("")

    # ---- 本次更新（分类） ----
    grouped: dict[str, list[str]] = {}
    for commit in commits:
        title = changelog_title(commit)
        if not title:
            continue
        grouped.setdefault(classify(title), []).append(title)

    lines.append("## 本次更新")
    lines.append("")
    if grouped:
        for title in [name for name, _ in GROUPS] + [OTHER_GROUP]:
            items = grouped.get(title)
            if not items:
                continue
            lines.append(f"### {title}")
            lines.append("")
            lines.extend(f"- {item}" for item in items)
            lines.append("")
    else:
        lines.append("本次没有功能改动，是一次纯构建 / 重新发布。")
        lines.append("")

    # ---- 提交明细 ----
    shown = commits[-40:]
    if shown:
        lines.append("<details>")
        lines.append(f"<summary>提交明细（{len(commits)} 个提交，点开看）</summary>")
        lines.append("")
        for commit in reversed(shown):
            lines.append(f"- `{commit['hash']}` {commit['subject']}")
            body_lines = [line.strip() for line in commit["body"].splitlines() if line.strip()]
            for body_line in body_lines[:10]:
                lines.append(f"  > {body_line}")
            if len(body_lines) > 10:
                lines.append(f"  > ……（还有 {len(body_lines) - 10} 行，见本次提交）")
        if len(commits) > len(shown):
            lines.append(f"- ……更早的 {len(commits) - len(shown)} 个提交见下方完整变更。")
        lines.append("")
        lines.append("</details>")
        lines.append("")

    # ---- 下载 ----
    lines.append("## 下载")
    lines.append("")
    if assets:
        lines.append("| 平台 | 文件 | 大小 | 说明 |")
        lines.append("| --- | --- | --- | --- |")
        for asset in assets:
            url = f"https://github.com/{repo}/releases/download/{tag}/{asset['name']}"
            lines.append(
                f"| {asset['platform']} | [`{asset['name']}`]({url}) | {asset['size']} | {asset['note']} |"
            )
        lines.append("")
        lines.append("> 体积以实际产物为准；同名资产重新上传会被覆盖。")
    else:
        lines.append("本次没有构建产物。")
    lines.append("")

    # ---- 安装 ----
    platforms = {asset["platform"] for asset in assets}
    if platforms:
        lines.append("## 怎么装")
        lines.append("")
        if "macOS" in platforms:
            lines.append("### macOS（15+）")
            lines.append("")
            lines.append("1. 下载 `tonicuisc-macos-universal.dmg`，双击打开；")
            lines.append("2. 把 `Tonicuisc` 拖进「应用程序」；")
            lines.append("3. 首次打开会被 Gatekeeper 拦（ad-hoc 签名、未公证），右键 App → **打开**，")
            lines.append("   或先执行一次：`xattr -dr com.apple.quarantine /Applications/Tonicuisc.app`。")
            lines.append("")
        if any(platform.startswith("Windows") for platform in platforms):
            lines.append("### Windows（10/11）")
            lines.append("")
            lines.append("1. 装包版：下载 `*-setup.exe` 双击安装；免安装版：下载 `*-portable.exe` 直接运行；")
            lines.append("2. 首次启动到「我的」里填服务器地址（例如 `http://192.168.1.10:8000`），再用设备码登录。")
            lines.append("")
        if any("iOS" in platform or "iPadOS" in platform for platform in platforms):
            lines.append("### iPhone / iPad（iOS 18+）")
            lines.append("")
            lines.append("1. 下载对应的未签名 `ipa`；")
            lines.append("2. 用 Sideloadly / AltStore / TrollStore 之类工具用自己的证书签一次名再装；")
            lines.append("3. 装完同样先填服务器地址、设备码登录。")
            lines.append("")
        if "Android" in platforms:
            lines.append("### Android（8.0+）")
            lines.append("")
            lines.append("1. 下载 `tonicuisc-android.apk`；")
            lines.append("2. 允许浏览器 / 文件管理器「安装未知来源应用」后安装；")
            lines.append("3. 打开 App，在「我的」里填服务器地址，再用设备码登录。")
            lines.append("")

    # ---- 系统要求 / 页脚 ----
    lines.append("## 系统要求")
    lines.append("")
    lines.append("- macOS 15+（Intel / Apple Silicon 通用）")
    lines.append("- Windows 10/11（x64、ARM64）")
    lines.append("- iOS / iPadOS 18+")
    lines.append("- Android 8.0+")
    lines.append("")
    lines.append("---")
    lines.append("")
    if prev_tag:
        lines.append(
            f"**完整变更**：[`{prev_tag}...{tag}`](https://github.com/{repo}/compare/{prev_tag}...{tag})"
        )
    else:
        lines.append(f"**完整变更**：[全部提交](https://github.com/{repo}/commits/{tag or 'HEAD'})")
    lines.append("")
    lines.append("<sub>本说明由 GitHub Actions 根据提交记录与构建产物自动生成。</sub>")

    text = "\n".join(lines).rstrip() + "\n"
    out.write_text(text, encoding="utf-8")
    try:
        print(f"已生成 {out}（{len(commits)} 个提交、{len(assets)} 个产物）")
    except UnicodeEncodeError:  # Windows 控制台偶尔不是 UTF-8，不影响写文件
        print(f"release notes written to {out}")
    return text


if __name__ == "__main__":
    try:
        build_notes()
    except Exception as error:  # noqa: BLE001 - 生成失败不应该挡住发版，退化成兜底说明
        fallback = (
            f"# Tonicuisc {env('VERSION') or ''}\n\n"
            f"构建时间：{env('BUILD_TIME') or '—'}\n\n"
            f"> 自动生成说明失败：`{error}`\n"
        )
        Path(env("OUT") or "release-notes.md").write_text(fallback, encoding="utf-8")
        print(f"生成 Release 说明失败，已写入兜底说明：{error}", file=sys.stderr)
