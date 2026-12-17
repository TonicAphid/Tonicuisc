<div align="center">

# Tonicuisc

**自建全栈音乐服务与多端原生客户端 · 一条命令拉起 API、托管 Redis、内置网页播放器与自动 HTTPS**

[![Server CI](https://github.com/TonicAphid/Tonicuisc/actions/workflows/server-ci.yml/badge.svg)](https://github.com/TonicAphid/Tonicuisc/actions/workflows/server-ci.yml)
[![Build & Release](https://github.com/TonicAphid/Tonicuisc/actions/workflows/build.yml/badge.svg)](https://github.com/TonicAphid/Tonicuisc/actions/workflows/build.yml)
[![Latest Release](https://img.shields.io/github/v/release/TonicAphid/Tonicuisc?style=flat-square&color=0ea5e9)](https://github.com/TonicAphid/Tonicuisc/releases)
![Platform](https://img.shields.io/badge/Apple-iOS%20%7C%20iPadOS%20%7C%20macOS%20%7C%20CarPlay-111827?style=flat-square)
![Windows](https://img.shields.io/badge/Windows-x64%20%7C%20ARM64-2563eb?style=flat-square)
![Stack](https://img.shields.io/badge/Stack-FastAPI%20%C2%B7%20Redis%20%C2%B7%20SwiftUI%20%C2%B7%20Tauri%202-059669?style=flat-square)

[功能概览](#功能概览) · [架构与目录](#架构与目录) · [快速开始](#快速开始) · [后端配置](#后端配置) · [HTTP 接口](#http-接口) · [管理控制台](#管理命令与控制台) · [登录与安全](#登录鉴权与设备管理) · [HTTPS 与部署](#https-与自建部署) · [核心机制](#核心机制) · [CI 与自检](#ci-发布与自检)

</div>

> [!IMPORTANT]
> 本项目仅用于个人学习与私有自建服务；音频、封面、歌词等版权与可用性均取决于上游数据源，请遵守当地法律法规与各平台服务条款。

---

## 功能概览

**Tonicuisc** 以自建 `tonicuisc_server` 为核心，同时面向原生 **Apple（iOS / iPadOS / macOS / CarPlay）**、**Windows（x64 / ARM64）** 与**零配置内置网页端**提供统一的多端音乐体验。

### 后端服务（`server/`）

- **单命令全栈托管**：`python -m tonicuisc_server` 自动检测、拉起并清理本地托管的 Redis；默认同时托管内置网页落地页 `/` 与播放器 `/music`，并按配置自动管理 Caddy 与双栈 HTTPS。
- **并发搜索与软刷新**：基于 `musicdl`（默认酷我音源）将多页请求拆包至线程池并行抓取，配合 Redis 两级 TTL 缓存，既能后台刷新新结果，又避免重复撞上游超时。
- **四级流媒体与按需缓存**：默认优先 302 跳转音源直链不占自建出口带宽；遇到 `410` 自动重搜续期；支持 `?relay=1` 与 HTTP `Range 206` 分片透传，以及 `/api/cache` 服务端整首缓存与并发受控的后台预热。
- **发现、歌单与听歌统计**：提供全局热门打散推荐（`/api/recommend`）、公开/私密自建歌单 CRUD 与搜索、单曲听歌时长上报及年度听歌贡献热力图（`/api/stats/heatmap`）。
- **歌单导入**：粘贴 QQ 音乐公开歌单的分享链接（`/api/import/qq`）即可后台拉取整张歌单，**8 路并发**匹配到自有音源后写成一个新歌单（支持「韩语标题 (中文翻译)」这类写法，命中后直接用 QQ albummid 写高清封面）；未匹配曲目单独列出，不需要任何第三方账号授权。
- **KRC 增强歌词与 QQ 封面补全**：聚合酷狗 KRC 逐字时间轴、音译、译文与纯 Python `pypinyin` 注音，清洗首尾制作名单；针对酷我/咪咕糊图并发查询 QQ 音乐高清封面并做三态记忆。
- **零外部库账户安全**：设备码配对 + 独立随机 `X-API-Key` + 账户密码（PBKDF2-HMAC-SHA256）+ 一次性恢复码，全程通过 Redis 持久化与内存限流防护。
- **MC 风格交互控制台**：前台运行期间提供 `>` 提示符，支持热查看设备、吊销令牌、重签证书、动态开关日志、热重载代码与平滑停机。

### 原生多端与内置网页

| 端别 | 技术栈与目标平台 | 核心能力与特性 |
| --- | --- | --- |
| **Apple 客户端** | SwiftUI 6 + `TonicKit`（`iOS` / `iPadOS` / `macOS` / `CarPlay`） | 三端一套代码；**CarPlay** 车载列表与播控；锁屏/控制中心支持「歌名 - 作者」+ 当前歌词双行显示与进度拖动；本机音频缓存（`Caches/AudioCache`，256~2048 MB 可调）与边播边存、封面磁盘缓存（`Caches/Covers`）、播放器**白色已播 + 灰色缓冲进度条**；推荐、自建歌单与听歌热力图；Keychain 凭据存储 |
| **Windows 客户端** | Tauri 2 + React 18 + Fluent UI 9（`x64` / `ARM64`） | 自绘极简标题栏与全窗口左右分栏播放页；Rust 拉起 `127.0.0.1` 随机端口 + 随机 Token 的 Axum 本地网关代理所有音频与封面请求；本机音频缓存（安装目录 `temp/audio/`，256~2048 MB 可调）与服务端 `/api/cache` 联动；推荐、自建歌单与听歌热力图；Windows 凭据管理器存储密钥；全局快捷键 |
| **内置网页端** | 零依赖原生 HTML / CSS / JS（默认由 Python 进程同源托管） | `/` 下载落地页（自动识别平台并通过 `/api/update` 回填最新版本号与安装包体积）+ `/music` 完整网页播放器；`tuisc_session`（HttpOnly Cookie）+ `tuisc_web_id`（浏览器指纹）重启自动续签；推荐、搜索、歌单、热力图、逐词 KRC 歌词、Range 拖拽、Media Session 与快捷键 |

---

## 架构与目录

### 系统拓扑

```mermaid
flowchart TB
    subgraph Clients["多端客户端"]
        Apple["Apple 客户端<br/>iOS · iPadOS · macOS · CarPlay<br/>(Keychain + Caches/AudioCache)"]
        Win["Windows 客户端<br/>Tauri 2 x64 / ARM64<br/>(Axum 本地网关 + temp/audio)"]
        Web["浏览器<br/>落地页 / · 播放器 /music<br/>(HttpOnly Cookie + 指纹续签)"]
    end

    subgraph Edge["接入层（按网络环境任选其一）"]
        Caddy["Caddy 自动托管 (默认)<br/>双栈 443 · DNS-01 证书 · zstd/gzip"]
        FRP["FRP 内网穿透 (FRP_MODE=1)<br/>跳过 Caddy · Uvicorn 直接托管 ACME 证书"]
        CF["Cloudflare Tunnel<br/>cloudflared → http://127.0.0.1:8000"]
    end

    subgraph Server["tonicuisc_server (FastAPI · 默认 127.0.0.1:8000)"]
        API["中间件链: 访问日志 → Web 会话桥接 → API Key 闸门"]
        Core["服务层: 并发搜索 · 四级播放/缓存 · 歌单/热力图 · 更新检查"]
        Enrich["增强引擎: 酷狗 KRC + pypinyin · QQ 高清封面补全"]
        Ops["运维内建: MC 风格 > 控制台 · lego ACME · 阿里云 DDNS"]
    end

    subgraph Data["数据与上游"]
        Redis[("Redis 持久化 (自动托管 :6390)<br/>用户 · 设备 · 歌单 · 听歌统计 · 搜索缓存")]
        Cache[("服务端磁盘缓存<br/>server/.cache/files (LRU 上限控制)")]
        Upstream["musicdl 音源 (酷我等) · 酷狗歌词 · QQ 封面 · GitHub Releases"]
    end

    Apple --> Edge
    Win --> Edge
    Web --> Edge
    Edge --> API
    API --> Core
    Core --> Enrich
    Core --> Redis
    Core --> Cache
    Enrich --> Upstream
    Core --> Upstream
```

### 仓库结构

```text
Tonicuisc/
├── server/                            # Python 后端（核心服务与 CLI）
│   ├── start.ps1 / start.sh           # 一键创建 venv、装依赖并启动服务
│   ├── requirements.txt               # 运行依赖（FastAPI / Uvicorn / musicdl / redis / pypinyin 等）
│   ├── requirements-dev.txt           # 测试依赖（pytest / httpx / fakeredis）
│   ├── .env.example                   # 环境变量模板（含搜索、缓存、Redis、Caddy/ACME、FRP 等注释）
│   ├── scripts/                       # 运维与烟雾脚本（6 个）
│   │   ├── check_imports.py           # 校验包内模块无导入错误/循环依赖
│   │   ├── fetch_redis.py             # 预下载 Redis 到 redis/<platform>/（离线部署备货）
│   │   ├── import_sqlite.py           # 将旧版 SQLite 数据迁入当前 Redis 存储
│   │   └── smoke.py / smoke_api.py / smoke_db.py
│   ├── tests/                         # pytest 测试集（24 个文件，430 个用例）
│   └── tonicuisc_server/
│       ├── __main__.py                # CLI 路由：无参数启动服务，有子命令执行管理动作
│       ├── core/                      # config / environment / tls / acme / caddy / ddns / locks / logging / song_ids
│       ├── storage/                   # redis_runtime + 11 个持久化仓储（devices / playlists / listening / search_cache 等）
│       ├── auth/                      # 设备码、账户密码、恢复码、速率限制、Token 校签
│       ├── lyrics/                    # KRC 解码、酷狗匹配、制作名单清洗、pypinyin 注音
│       ├── services/                  # 并发搜索、四级流媒体与缓存、discover 推荐、QQ 封面、GitHub 更新检查
│       ├── api/                       # app 装配、中间件、10 个路由模块（account / cache / discover / media / site 等）
│       ├── web/                       # 设备码批准页 /login 与网页端内存会话管理
│       └── cli/                       # launch 启动器、commands 子命令、MC 风格 console 交互循环
├── lab/                               # 当前活跃的原生客户端
│   ├── apple/                         # Apple 三端（Swift Package TonicKit + XcodeGen project.yml）
│   │   ├── Package.swift              # Swift 6 工具链（iOS 18+ / macOS 15+）
│   │   ├── project.yml                # 生成 Tonicuisc-iOS / Tonicuisc-iPadOS / Tonicuisc-macOS
│   │   ├── Apps/                      # 各平台入口（含 iOS CarPlaySceneDelegate 与 Info.plist）
│   │   ├── Sources/                   # TonicCore（Player / AudioCache / API）/ TonicDesign / TonicUI
│   │   └── Tests/TonicCoreTests/      # SwiftPM 单元测试（4 个文件，44 个用例）
│   └── win/                           # Windows 桌面端（Tauri 2 + React + Fluent UI）
│       ├── package.json               # Vite 6 + React 18 + Zustand 5 + Fluent UI 9
│       ├── src/                       # pages（Discover / Library / Playlist / Search / Profile / Settings）与 components
│       └── src-tauri/src/             # Rust 网关（gateway.rs）、本机缓存（cache.rs）、凭据与系统命令
│   └── android/                       # Android 客户端（Kotlin + Jetpack Compose，功能对标 iOS）
│       ├── app/src/main/java/         # data（模型 / API / 存储）/ playback / session / ui（Compose 页面）
│       └── app/build.gradle.kts       # AGP 8.7 + Kotlin 2.0 + Compose，Media3 播放与通知栏控制
├── webapp/                            # 网页落地页 & 网页播放器静态资源
│   ├── public/                        # index.html / music/index.html（默认由 Python 进程直接托管）
│   └── server.js                      # 零依赖 Node 18+ 独立旧入口（TONICUISC_WEB_BUILTIN=0 时使用）
├── deploy/                            # 部署配置与隧道文档
│   ├── Caddyfile.template             # 自动生成 Caddyfile 的模板（已开 zstd/gzip 与流式 flush_interval -1）
│   ├── update_dns.py / .aliyun.env.example  # 阿里云双栈 DDNS 更新脚本与模板
│   ├── open-firewall.ps1              # Windows 入站 80 / 443 防火墙规则脚本
│   ├── free-frp-relay.md              # 无公网 IPv4 时的 ChmlFrp/OpenFrp 双栈穿透方案
│   └── cloudflare-tunnel.md           # Cloudflare Tunnel 零开放端口穿透文档
├── redis/                             # 托管 Redis 二进制目录（按 win/ 与 linux/ 存放，首次启动自动填充）
└── .github/
    ├── workflows/
    │   ├── server-ci.yml              # 服务端编译检查、导入检查与 387 个 pytest 自动化测试
    │   ├── android-ci.yml             # 动了 lab/android 时快速编译 Debug APK
    │   └── build.yml                  # Apple（macOS/iOS/iPadOS）、Windows（x64+ARM64）与 Android（APK）构建发布
    └── scripts/release_notes.py       # 按提交记录与构建产物自动写 Release 说明
```

> [!NOTE]
> 仓库根目录下可能仍保留历史迭代遗留目录（如早期 Flutter 客户端原型 `app/` 与辅助工具 `tool/`），日常开发、构建与发行均以上述 `server/`、`lab/apple/`、`lab/win/`、`lab/android/` 与 `webapp/` 为准。

---

## 快速开始

### 1. 启动后端（含内置网页、托管 Redis 与自动 Caddy）

**Windows PowerShell：**

```powershell
cd server
.\start.ps1
```

**macOS / Linux：**

```bash
cd server
chmod +x start.sh
./start.sh
```

脚本首次运行时会自动完成以下全部准备工作：
1. 创建虚拟环境 `server/.venv` 并安装 `requirements.txt` 依赖；
2. 若未在 `server/.env` 配置外置 `TONICUISC_REDIS_URL`，自动检查并在缺失时下载 Redis 到 `redis/<平台>/`，数据持久化至 `server/.cache/redis/`；
3. 自动拉起服务并在控制台打印可访问的**落地页** `/`、**网页播放器** `/music` 与**设备配对页** `/login`，随后进入 MC 风格 `>` 交互控制台。

> [!TIP]
> 在家里配合域名部署时，只需将 `server/.env.example` 复制为 `server/.env` 并填入 `TONICUISC_PUBLIC_URL=https://你的域名`；重启即可自动启用 Caddy 双栈反向代理。

### 2. 使用内置网页播放器

服务启动后无需额外启动 Node 进程，直接在浏览器打开控制台输出的链接即可：

- **下载落地页**（`/`）：展示跨端介绍，通过 `/api/update` 获取最新版本号并经 `/download/{platform}` 同源分发安装包；
- **网页播放器**（`/music`）：首次访问展示 6 位设备码与配对链接，批准后自动建立长期会话。

### 3. 编译或运行 Apple 客户端（macOS / iOS / iPadOS / CarPlay）

需要 Xcode 16+ 与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)：

```bash
cd lab/apple
xcodegen generate
open Tonicuisc.xcodeproj
```

- 包含 `Tonicuisc-macOS`、`Tonicuisc-iOS`、`Tonicuisc-iPadOS` 三个 Scheme；
- 已内置 **CarPlay** 场景委托（`CarPlaySceneDelegate`）与音频后台模式声明，安装至 iPhone 后连接车载 CarPlay 即可直接使用；
- 仅运行核心逻辑与缓存单测可执行：`cd lab/apple && swift test`。

### 4. 编译或运行 Windows 客户端（x64 / ARM64）

需要 Node 22+ 与 Rust 工具链（`stable`）：

```powershell
cd lab/win
npm install
npm run tauri dev      # 开发热重载
npm run tauri build    # 打包发布版（NSIS 安装器 + 单文件）
```

> [!TIP]
> 个人自用或公网直连可直接前往 [GitHub Releases](https://github.com/TonicAphid/Tonicuisc/releases) 下载已编译好的安装包（支持 macOS 通用版与 Windows x64 / ARM64）。

### 5. 编译 Android 客户端

需要 JDK 17+ 与 Android SDK 35（`ANDROID_HOME` 指向 SDK 目录即可）：

```bash
cd lab/android
gradle assembleDebug        # 产物：app/build/outputs/apk/debug/app-debug.apk
```

> 版本号与其它端一致：CI 里通过 `TONIC_VERSION` / `TONIC_BUILD` 注入构建时间版本号。

### 6. 首次配对登录

1. 打开任一客户端，填写服务端地址（支持 `https://域名`、局域网 IP 或 `域名:端口`），点击**登录**获得 **6 位设备码**（例如 `ABCD-12`）；
2. 在手机或电脑浏览器打开 `https://你的服务端/login`（网页端可直接点击提示中的一键链接）；
3. 首次登录设置**用户名**和**登录密码**并批准设备——**系统会同时生成一枚一次性恢复码**，请务必抄录保存；
4. 后续新设备在 `/login` 输入用户名 + 密码即可批准接入；如使用内置网页播放器 `/music`，同源浏览器会通过指纹自动续签，服务端重启后无需重新扫码/输入设备码。

---

## 后端配置

配置文件默认读取 `server/.env`（模板见 `server/.env.example`），亦可先通过 `python -m tonicuisc_server env <uisc|tuisc>` 切换运行环境。

### 基础监听、内置网页与客户端更新

| 变量名 | 默认值 | 说明 |
| --- | --- | --- |
| `TONICUISC_ENV` | 自适应解析 | 环境切换标识（支持 `uisc` / `tuisc`，亦可通过 `env` 子命令持久化写入） |
| `TONICUISC_HOST` | `127.0.0.1` | 后端监听地址；配合 Caddy / FRP 时保持回环防止绕过鉴权；裸奔局域网直连可设为 `0.0.0.0` |
| `TONICUISC_PORT` | `8000` | 后端 HTTP 监听端口 |
| `TONICUISC_PUBLIC_URL` | 空 | 对外访问根 URL（如 `https://music.example.com`），用于启动横幅与自动配置 Caddy/ACME 站点 |
| `TONICUISC_THREADS` | `64` | `asyncio.to_thread` 异步线程池上限（承载搜索、下载与 Redis 调用） |
| `TONICUISC_TRUST_PROXY` | `1` | 是否信任反代注入的 `X-Forwarded-For`（限速按真实来源 IP 计算） |
| `TONICUISC_WEB_BUILTIN` | `1` | 是否由 Python 进程直接托管落地页 `/` 与播放器 `/music`（`0` 回退外置 Node 入口） |
| `TONICUISC_WEB_PORT` | `0` | 仅在 `TONICUISC_WEB_BUILTIN=0` 时生效的独立网页端口 |
| `TONICUISC_WEB_PUBLIC` | `webapp/public` | 内置网页静态资源根目录 |
| `TONICUISC_WEB_SESSION_TTL` | `604800` | 网页端 HttpOnly 内存会话有效期（秒，默认 7 天） |
| `TONICUISC_WEB_REMEMBER` | `1` | 是否启用浏览器长期指纹（`tuisc_web_id`），在服务端重启后自动恢复登录 |
| `TONICUISC_WEB_REMEMBER_TTL` | `2592000` | 浏览器指纹绑定有效期（秒，默认 30 天，每次恢复成功自动续期） |
| `TONICUISC_GITHUB_REPO` | `TonicAphid/Tonicuisc` | 检查客户端更新与同源下载使用的 GitHub 仓库 |
| `TONICUISC_GITHUB_TOKEN` | 空 | 可选 GitHub Token，提高 Releases API 速率配额 |

### 音源、搜索与增强引擎

| 变量名 | 默认值 | 说明 |
| --- | --- | --- |
| `TONICUISC_SOURCES` | `kuwo` | 启用的音源别名列表（逗号分隔；支持 `kuwo`、`migu`、`netease`、`qq`、`kugou` 等） |
| `TONICUISC_SEARCH_SIZE` | `5` | 每个音源的最小抓取基准条数 |
| `TONICUISC_SEARCH_SIZE_PER_PAGE` | `1` | 并发分片时单次请求至少抓取的歌曲条数 |
| `TONICUISC_SEARCH_THREADS` | `10` | 每个音源的并发搜索线程数（防上游限流可降回 `5`） |
| `TONICUISC_SEARCH_PAGE_SIZE` | `15` | 客户端单页返回条数 |
| `TONICUISC_SEARCH_MAX` | `60` | 单次搜索允许抓取的总条数上限 |
| `TONICUISC_SEARCH_TTL` | `86400` | 搜索结果在 Redis 中的强缓存 TTL（秒，默认 24 小时） |
| `TONICUISC_SEARCH_SOFT_TTL` | `600` | 搜索软刷新窗口（秒，默认 10 分钟；窗口内直接回缓存并异步更新） |
| `TONICUISC_QQ_COVER` | `1` | 是否自动用 QQ 音乐高清封面替换酷我/咪咕糊图 |
| `TONICUISC_QQ_COVER_THREADS` | `8` | 封面补全并发线程数 |
| `TONICUISC_QQ_COVER_WAIT` | `25` | `/api/covers` 单次最长等待查询收尾时间（秒） |
| `TONICUISC_QQ_COVER_CACHE` | `2048` | 封面结果内存 LRU 记忆条数 |

### 缓存策略、直链寿命与 Redis 托管

| 变量名 | 默认值 | 说明 |
| --- | --- | --- |
| `TONICUISC_CACHE_DIR` | `server/.cache` | 服务端音频缓存与持久化数据根目录 |
| `TONICUISC_CACHE_MAX_MB` | `4096` | `<cache_dir>/files` 音频缓存磁盘上限（MB），超限按 LRU 淘汰；`0` 表示不限制 |
| `TONICUISC_CACHE_RATE_LIMIT_MB` | `4` | 向客户端发送服务端缓存/下载音频时的单连接限速（MB/s，默认 4；`0` = 不限速，防止瞬间打满上行带宽） |
| `TONICUISC_CACHE_PLAYED` | `0` | 听过后是否在后台自动补全整首至服务端缓存（小带宽出口建议保持关闭） |
| `TONICUISC_CACHE_FIRST` | `0` | 服务端已有整首缓存时是否优先直接发文件（默认关，仍以 302 直链优先；客户端可通过 `?cache=1` 按需请求） |
| `TONICUISC_CACHE_PLAYBACK_WORKERS` | `2` | 后台补缓存（`TONICUISC_CACHE_PLAYED` 与 `POST /api/cache/{id}`）并发上限 |
| `TONICUISC_DOWNLOAD_TIMEOUT` | `1800` | `/api/download` 最长等待超时（秒） |
| `TONICUISC_URL_TTL` | `1800` | 通用音源直链有效信任时长（秒，默认 30 分钟） |
| `TONICUISC_URL_TTL_KUWO` | `6900` | 酷我直链信任时长（秒，实测 2 小时失效，预留 5 分钟安全余量） |
| `TONICUISC_URL_TTL_MIGU` | `604800` | 咪咕直链信任时长（秒，默认 7 天） |
| `TONICUISC_REDIS_URL` | 空 | 外置 Redis 连接串（填入后转为纯连接模式，不再托管本地进程） |
| `TONICUISC_REDIS_HOST` | `127.0.0.1` | 托管/默认 Redis 主机 |
| `TONICUISC_REDIS_PORT` | `6390` | 托管/默认 Redis 端口（错开常见 `6379` 防冲突） |
| `TONICUISC_REDIS_DB` | `0` | Redis 数据库序号 |
| `TONICUISC_REDIS_SERVER` | 空 | 手动指定 `redis-server` 可执行文件路径 |
| `TONICUISC_REDIS_DIR` | `redis/` | 自动下载的 Redis 二进制存放目录 |
| `TONICUISC_REDIS_AUTOSTART` | `1` | 服务端启动时自动拉起托管 Redis 并在退出时关闭 |
| `TONICUISC_REDIS_DOWNLOAD` | `1` | 找不到二进制时自动下载对应平台 Redis |
| `TONICUISC_REDIS_APPENDONLY` | `1` | 托管 Redis 开启 AOF 持久化（落盘至 `<cache_dir>/redis/`） |

### 鉴权、HTTPS、Caddy、ACME 与 FRP 模式

| 变量名 | 默认值 | 说明 |
| --- | --- | --- |
| `TONICUISC_AUTH` | `1` | 是否强制开启设备级 `X-API-Key` 鉴权（设 `0` 将对全网裸露所有 API） |
| `TONICUISC_DEVICE_CODE_TTL` | `600` | 设备码有效时间（秒，默认 10 分钟） |
| `TONICUISC_TLS_CERT` | 空 | 自定义或原生 TLS 证书链 PEM 路径（与 `TONICUISC_TLS_KEY` 成对提供时启用） |
| `TONICUISC_TLS_KEY` | 空 | 自定义或原生 TLS 私钥 PEM 路径 |
| `TONICUISC_HTTPS_PORT` | `443` | Caddy 对外监听的 HTTPS 端口；443 被封时可设为非标端口（如 `8443`） |
| `TONICUISC_FRP_MODE` | `0` | 设为 `1` 开启 FRP 内网穿透模式：跳过启动 Caddy 防抢占 443/2019，由 Uvicorn 自动加载 `deploy/.caddy/` ACME 证书直接终止 TLS |
| `TONICUISC_CADDY_SERVER` | 空 | 手动指定 `caddy` 可执行文件路径 |
| `TONICUISC_CADDY_DOWNLOAD` | `1` | 缺失 Caddy 时自动下载（经镜像加速） |
| `TONICUISC_CADDY_AUTOSTART` | `1` | 启动服务端时自动同步并拉起 Caddy |
| `TONICUISC_CADDY_LOG` | `file` | Caddy 日志去向：`file`（写 `deploy/.caddy/caddy.log`）或 `console`（打到终端） |
| `TONICUISC_CADDY_DIR` | `deploy/` | Caddy 配置与二进制目录 |
| `TONICUISC_ACME_DNS01` | `1` | 使用内置 `lego` + 阿里云 DNS-01 签发 Let's Encrypt 证书（无需入站 80/443） |
| `TONICUISC_ACME_EMAIL` | 空 | ACME 证书到期提醒联系邮箱 |
| `TONICUISC_ACME_CA` | 空 | 自定义 ACME 服务器地址（调试防限额可填 Let's Encrypt staging URL） |

---

## HTTP 接口

除标明「免鉴权」的接口外，其余全部 `/api/*` 路由均受 `auth_guard` 保护，需在请求头携带 `X-API-Key`（内置网页播放器 `/music` 通过 HttpOnly Cookie 由 `web_session` 中间件自动换取）。

### 1. 健康检查与客户端更新

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/health` / `/health` | 免鉴权 | 探测服务状态、可用音源、认证开关及账户初始化状态 |
| `GET` | `/api/update` | 免鉴权 | 查询 GitHub 最新 Release 版本、发布说明与匹配资产（支持 `platform`、`arch`、`current`） |

### 2. 账号与设备配对

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `POST` | `/api/device/start` | 免鉴权 | 申请 6 位设备码与轮询密钥 `poll_secret` |
| `POST` | `/api/device/status` | 免鉴权 | 轮询设备码批准状态；批准后一次性返回 `api_key` |
| `GET` | `/api/me` | 需要 | 获取当前设备与所属账户摘要信息 |
| `GET` | `/api/devices` | 需要 | 列出当前账户名下所有已授权设备 |
| `DELETE` | `/api/devices/{device_id}` | 需要 | 吊销指定设备密钥（立即失效） |
| `GET/POST` | `/login` | 免鉴权 | 浏览器端设备码批准页面（支持首次初始化密码、老用户批准与恢复码重置） |

### 3. 发现推荐、听歌统计与自建歌单

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/recommend` | 需要 | 基于全站曲库热度打散生成推荐列表（支持 `limit` 与可复现 `seed`） |
| `POST` | `/api/listen` | 需要 | 上报单曲有效听歌秒数（封顶 6 小时，限流保护） |
| `GET` | `/api/stats/heatmap` | 需要 | 获取指定年份的每日听歌贡献热力图数据 |
| `GET` | `/api/stats/listen` | 需要 | 获取个人累计听歌时长、次数与常听歌曲排行 |
| `GET` | `/api/playlists` | 需要 | 获取当前账户下的全部自建歌单 |
| `POST` | `/api/playlists` | 需要 | 创建歌单（支持设置名称、简介与 `public` 公开/私密） |
| `GET` | `/api/playlists/search` | 需要 | 按关键词搜索公开歌单 |
| `GET/PATCH/DELETE` | `/api/playlists/{playlist_id}` | 需要 | 查看歌单详情及曲目列表、编辑元数据、删除歌单（私密歌单对非属主返回 404） |
| `POST/DELETE` | `/api/playlists/{playlist_id}/items...` | 需要 | 向歌单添加歌曲或移除指定 `song_id` |
| `POST` | `/api/import/qq` | 需要 | 导入 QQ 音乐公开歌单分享链接（`url` 字段），`202` 立即返回 `job_id`，后台并发拉取并逐首匹配成新歌单 |
| `GET` | `/api/import` | 需要 | 最近的导入任务列表 |
| `GET/DELETE` | `/api/import/{job_id}` | 需要 | 查询导入进度（`total` / `matched` / `unmatched` / `playlist_id`）或取消任务 |

### 4. 搜索、封面与曲库

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/sources` | 需要 | 查看当前已启用音源列表 |
| `GET` | `/api/search` | 需要 | 分页并发搜歌（`q`、`page`、`limit`、`refresh`），返回 `total` 与 `has_more` |
| `GET` | `/api/artist` | 需要 | 查看歌手详情/代表作搜索视图 |
| `GET` | `/api/history` | 需要 | 读/清个人搜索历史关键词 |
| `POST` | `/api/covers` | 需要 | 批量提交 `song_id` 补齐 QQ 音乐高清封面（已定论直接回图，未收尾不返回等待下次轮询） |
| `GET` | `/api/library/summary` | 需要 | 汇总 `favorites`、`recent`、`downloads` 等分类条数与最近封面 |
| `GET/POST/DELETE` | `/api/library/{kind}` | 需要 | 读取、写入或清空指定分类曲库（`favorites` / `recent` / `downloads` 等） |
| `DELETE` | `/api/library/{kind}/{item_id}` | 需要 | 从指定分类移除单首歌曲 |

### 5. 媒体流、歌词、缓存与内置网页入口

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/url/{item_id}` | 需要 | 预检或刷新音源 CDN 直链（自动触发过期重搜） |
| `GET` | `/api/lyric/{item_id}` | 需要 | 获取增强歌词（KRC 逐字 + 音译 + 翻译 + 拼音 + 普通 LRC 结构化 JSON） |
| `GET` | `/api/stream/{item_id}` | 需要 | 音频播放主入口：默认优先 302 直链；支持 `?cache=1` 优先读服务端缓存、`?relay=1` 服务端代理中转及 HTTP `Range 206` |
| `GET` | `/api/download/{item_id}` | 需要 | 触发并流式返回完整音频文件（带 `Content-Disposition` 下载头） |
| `GET` | `/api/cache` | 需要 | 批量询问指定 `ids`（最多 200 首）哪些已有整首服务端缓存（纯本地查询，不联网） |
| `GET` | `/api/cache/stats` | 需要 | 查看服务端音频缓存目录文件数、已用空间与配额上限 |
| `GET/HEAD/POST` | `/api/cache/{item_id}` | 需要 | `GET/HEAD` 直接读取服务端整首缓存文件（支持 `Range 206`）；`POST` 提交后台按需预热任务 |
| `GET` | `/`、`/music`、`/download/{platform}` | 网页态 | 内置落地页、网页播放器与同源下载中转；`/music/api/session*` 管理网页指纹与设备码轮询 |

---

## 管理命令与控制台

### 命令行工具（`python -m tonicuisc_server <子命令>`）

| 命令 | 说明 |
| --- | --- |
| `devices`（别名 `list`） | 列出全部账户与已授权设备 |
| `revoke <device_id>` | 吊销指定设备（支持只输入 ID 前几位前缀） |
| `set-password <username>` | 交互重置指定账户登录密码 |
| `recovery-code <username>` | 为账户生成新的一次性恢复码 |
| `cleanup` | 清理已吊销设备与过期/无主的设备码记录 |
| `redis` | 查看 Redis 连接类型、占用键数与内存统计 |
| `clear-cache` | 清空 Redis 中的搜歌结果缓存与过期直链缓存 |
| `env [uisc\|tuisc]` | 查看或切换持久化环境配置文件 |
| `cert <域名或IP>` | 生成本地/局域网自签 ECC P-256 HTTPS 证书与私钥（写入 `server/.certs/`） |
| `acme [--status\|--issue\|--force\|--staging]` | 使用 `lego` + 阿里云 DNS-01 查看、签发、强制续签 Let's Encrypt 证书 |
| `caddy [--status\|--download\|--generate\|--validate\|--start\|--log]` | 管理内嵌 Caddy 下载、生成 `Caddyfile`、语法校验、前台拉起与日志查看 |
| `ddns [set-key\|check\|run\|install\|status\|remove]` | 配置阿里云 RAM AK、测试解析、立即更新或安装跨平台双栈 DDNS 定时任务 |
| `migrate-ids` | 将存量旧格式歌曲 ID（`Source:id`）与缓存文件一键平滑迁移至哈希 ID |

### 服务端运行期 `>` 交互控制台

在前台窗口运行服务期间，可随时直接输入以下命令（日志打印时会自动擦除并重画 `>` 提示符）：

```text
h                 显示帮助
l                 列出所有账户和已授权设备
r <id>            吊销设备（id 可只输前几位）
p <user>          为指定账户重置密码
c <user>          生成新的一次性恢复码
x                 清理无主与已吊销的设备记录
rd                查看 Redis 运行状态
cc                清空搜歌结果缓存
migrate (mg)      迁移存量老格式歌曲 ID 与缓存文件
env               查看当前运行环境
acme              查看 ACME 证书路径与有效期
log [on|off]      动态开启或关闭 [access] HTTP 访问日志
restart           热重启服务（重新加载代码与 .env 配置）
q                 安全停机（依次收拢线程池与托管的 Redis / Caddy）
```

---

## 登录鉴权与设备管理

### 设备码配对流程

```mermaid
sequenceDiagram
    actor User as 用户
    participant Client as 客户端 (Apple / Windows / Web)
    participant Server as tonicuisc_server
    participant Browser as 浏览器 (/login)

    Client->>Server: POST /api/device/start (设备名称)
    Server-->>Client: user_code (6位) + poll_secret
    User->>Browser: 打开 https://服务端/login 输入 user_code
    alt 首次使用（尚无账户）
        User->>Browser: 设置用户名与密码，提交批准
        Browser-->>User: 显示「一次性恢复码」（请抄录保存）
    else 已有账户
        User->>Browser: 输入用户名与密码批准（忘密可用恢复码重置）
    end
    Browser->>Server: POST /login 标记请求为 approved 并生成 api_key
    loop 客户端轮询（含节流保护）
        Client->>Server: POST /api/device/status (user_code + poll_secret)
        Server-->>Client: approved + api_key（下发后立即从待签发池销毁）
    end
    Client->>Client: 写入系统安全区（Apple Keychain / Win 凭据库 / Web HttpOnly Cookie）
```

### 六道安全防线

1. **隔离配对凭据**：`user_code` 仅作为展示在登录页的短码，真正换取密钥必须同时持有客户端私有高熵 `poll_secret`（192 bit）；
2. **一次性下发**：`api_key` 明文只在 `POST /api/device/status` 返回一次，服务端存储侧仅保存不可逆 `SHA-256` 哈希（常量时间比对 `hmac.compare_digest`）；
3. **无密码锁死保护**：设备级密钥独立签发，所有密码重置及恢复码使用均有严格原子锁与状态消耗机制；
4. **日志脱敏**：访问日志仅记录路由路径，屏蔽 `query` 参数防止 `poll_secret` 落盘；
5. **分组速率限制**：针对设备码签发、状态轮询、密码校验、搜索及听歌上报分别施加独立滑动窗口限流（兼容反代 `X-Forwarded-For`）；
6. **系统级密钥托管**：
   - **Apple 端**：存入系统 **Keychain**（`CredentialStore.swift`）；
   - **Windows 端**：存入 **Windows 凭据管理器**（Rust `keyring` crate，目标域 `com.tonicuisc.win`）；
   - **Web `/music` 端**：`api_key` 仅保留在服务端内存中，浏览器仅持有 `HttpOnly; SameSite=Lax` 会话 Cookie `tuisc_session` 与长期指纹 `tuisc_web_id`；服务端重启后凭未吊销设备的指纹自动续签，且不重复产生冗余设备条目。

---

## HTTPS 与自建部署

为满足 iOS `ATS` 与跨平台浏览器安全策略，外网访问推荐采用全链路 **HTTPS**。服务端内置了多种开箱即用的拓扑方式：

### 方案一：家庭双栈公网 + 内置 Caddy（默认推荐）

国内住宅宽带往往**没有公网 IPv4（NAT444）**但拥有原生 **公网 IPv6**，或 80/443 被运营商阻断。服务端默认采用「**Caddy 自动反代 + lego DNS-01 签发证书 + 阿里云双栈 DDNS**」的组合：

- 只要在 `server/.env` 中设置了 `TONICUISC_PUBLIC_URL=https://你的域名`，运行 `python -m tonicuisc_server` 即自动在 `deploy/` 下维护 `Caddyfile` 并拉起 Caddy（默认监听双栈 HTTPS，转发至本地 `127.0.0.1:8000`）；
- **DNS-01 证书**：因为家宽常封 80/443，Caddy 自带的 HTTP-01 挑战常失败；`acme` 命令集成 `lego` 调阿里云 DNS 接口完成域名验证，**完全不需要放行入站 80 端口**，证书保存在 `deploy/.caddy/`；
- **开机与防火墙**：Windows 用户可用 `deploy/open-firewall.ps1` 一键放行入站 TCP 80/443；路由器需将 IPv6 防火墙放行至运行服务的主机及对应端口。

<details>
<summary>展开查看：双域名解析规划、阿里云 RAM 最小权限、IPv6 临时地址坑与 8443 非标端口切替方案</summary>

#### 1. 域名与双栈解析注意事项
- **双域名 / 子域名隔离**：建议将音乐服务放在专用二级域名（例如 `music.example.com`），避免与主站或根域混淆；若国内直连被运营商拦截 HTTP/443，见下文「8443 备选端口」；
- **阿里云 RAM 最小权限策略**：在阿里云 RAM 控制台创建子用户并仅授予 **`AliyunDNSFullAccess`** 权限，再运行 `python -m tonicuisc_server ddns set-key` 交互填入 AccessKey（凭据独立落盘至 `deploy/.aliyun.env`）；
- **DDNS 定时任务**：执行 `python -m tonicuisc_server ddns install --every 10m` 可自动注册系统级定时任务（Windows 任务计划程序 / Linux cron），每 10 分钟比对本地公网 IPv4 与 IPv6 变更。

#### 2. Windows IPv6「临时地址」与路由稳定性坑
- Windows 默认开启 IPv6 隐私扩展（Temporary Address），每隔数小时会轮换一次对外出站地址；
- `deploy/update_dns.py` 会显式优先选取稳定的非临时公网 IPv6 地址（并剔除 `fe80::` 链路本地与 `fc00::/fd00::` 内网地址）写入 `AAAA` 记录，并在路由器放行对应 MAC/固定后缀规则时保持长时间不掉线。

#### 3. 备选方案：若宽带彻底封死 443，6 步切换 8443 非标端口
1. 在路由器将 IPv6 / IPv4 转发规则的外部端口改为 `8443`；
2. 若使用 Windows 本机防火墙，改放行入站 TCP `8443`；
3. 修改 `server/.env`：`TONICUISC_HTTPS_PORT=8443` 与 `TONICUISC_PUBLIC_URL=https://你的域名:8443`；
4. 证书本身通过 DNS-01 签发，**与端口无关，无需重新申请证书**；
5. 重启 `tonicuisc_server`，会自动重新生成带 `:8443` 的 `Caddyfile` 并拉起 Caddy；
6. 客户端登录地址改为填写 `https://你的域名:8443` 即可。

</details>

### 方案二：无公网环境 — FRP 内网穿透模式（`TONICUISC_FRP_MODE=1`）

当部署环境既无公网 IPv4 也无可用 IPv6 时，可配合 **ChmlFrp / OpenFrp** 等免费 TCP/HTTPS 节点穿透到公网（详见 [`deploy/free-frp-relay.md`](deploy/free-frp-relay.md)）：

- 在 `server/.env` 中设置 **`TONICUISC_FRP_MODE=1`**；
- 开启该模式后，后端会**自动跳过启动 Caddy**（彻底避免 Caddy 抢占本机 `443` / `2019` 端口与 FRP 冲突）；
- 若未手动指定 `TONICUISC_TLS_CERT/KEY`，`launch.py` 会自动读取之前 `acme` 签发在 `deploy/.caddy/` 下的证书，由 **Uvicorn 直接终止 TLS** 对接 FRP 隧道，同时可配合阿里云「IPv6 走直连 AAAA + IPv4 走隧道节点 A 记录」实现智能双栈分流。

### 方案三：零入站端口 — Cloudflare Tunnel

若完全不想折腾路由器、防火墙或域名证书，可直接在本机运行 `cloudflared` 隧道将公网请求安全转发至明文 `http://127.0.0.1:8000`（需关闭内置 Caddy：`TONICUISC_CADDY_AUTOSTART=0`）。详细配置步骤见 [`deploy/cloudflare-tunnel.md`](deploy/cloudflare-tunnel.md)。

### 方案四：纯内网 / 自签证书

仅在家庭局域网内访问时，可执行 `python -m tonicuisc_server cert 192.168.1.100` 生成包含 SAN 的 ECC P-256 证书至 `server/.certs/`，并在 `.env` 中指定 `TONICUISC_TLS_CERT` 与 `TONICUISC_TLS_KEY`（并设 `TONICUISC_CADDY_AUTOSTART=0`）。

---

## 核心机制

### 1. 四级音频播放与边播边存链路

为了同时兼顾**家用小水管（3~10 Mbps 上行）低负载**与**离线/大带宽高频秒开**，Apple 与 Windows 客户端统一采用如下四级回退架构：

```mermaid
flowchart LR
    Start["用户点击播放"] --> L1{"① 本机音频缓存命中?<br/>Apple: Caches/AudioCache<br/>Win: temp/audio"}
    L1 -- "命中" --> Play1["本地文件直接秒开"]
    L1 -- "未命中" --> L2{"② 服务端缓存命中?<br/>HEAD / GET /api/cache/{id}"}
    L2 -- "命中" --> Play2["从服务端 Range 拉取播放"]
    L2 -- "未命中" --> L3["③ 请求 /api/url/{id}<br/>获取音源 CDN 直链"]
    L3 -- "直链可用" --> Play3["客户端直连 CDN 播放<br/>不消耗自建服务器出口"]
    Play3 -. "异步边播边写" .-> LocalWrite["写入本机音频缓存"]
    Play3 -. "异步预热 (按需)" .-> ServerWarm["POST /api/cache/{id}<br/>有界线程池后台补全"]
    L3 -- "直链超时 / 410 / 跨域" --> L4["④ 回退 /api/stream/{id}<br/>服务端代理中转 (支持 Range 206)"]
```

- **不写死在服务端代跑**：酷我 CDN 直链约 2 小时过期（`TONICUISC_URL_TTL_KUWO=6900`），客户端遇到 410 会自动刷新链路，而 `Range 206` 随机拖拽切片透传不触发冗余落盘，避免磁盘与带宽双浪费。
- **双端本地缓存控制**：Apple 端（`AudioCache` + `StreamingCacheLoader`）与 Windows 端（`cache.rs`）均支持在设置页一键开关缓存并调节上限（`256 / 512 / 1024 / 2048 MB`），Apple 端还在播放进度条上额外渲染**白色已播 + 灰色缓冲进度**指示。

### 2. 增强歌词流水线

`tonicuisc_server/lyrics` 将原本参差不齐的文本升级为多轨对齐结构：
- **多轨解析**：自动从酷狗接口匹配对应歌曲，解密 `.krc` 逐字时间轴，并提取自带的**音译**与**中文翻译**轨道；
- **纯 Python 注音**：对于无音译轨的中文歌词，利用 `pypinyin` 实时补充拼音标注；
- **结构化清洗**：识别并剔除歌名、作词、作曲、编曲等非演唱制作名单行（仅按结构规则判断，不误删正歌歌词）。

### 3. QQ 音乐高清封面补全

针对酷我等音源常返回低清甚至默认占位封面的问题，后端设计了**异步非阻塞 + 三态缓存**机制：
- 搜索返回时先以原图或占位回传，同时投递至 8 线程后台线程池查询 QQ 音乐高清专辑图；
- 前端（Apple `CoverImages` 含磁盘 `Caches/Covers`、Win、Web）随后批量轮询 `POST /api/covers`：已查得高清图返回新 URL；确定无结果写空定案避免重复查；仍在请求上游则暂不返回该 ID，等几秒后再问。
- 上游容错：QQ 搜索接口有 `c.y.qq.com` / `c6.y.qq.com` 两个边缘节点，一台 5xx 自动换另一台；返回 200 却是限流 HTML / `code != 0` 也算失败，不会误记成「查过、没有」；连续失败 6 次熔断 45 秒，避免 `/api/covers` 在上游故障时干等二十多秒，也避免继续打已经挂掉的接口。

### 4. Redis 全托管持久化与分层存储

- **零额外运维**：Windows/Linux 下服务启动时若未配置外置 `TONICUISC_REDIS_URL`，自动下载或唤醒托管在 `redis/` 目录的实例（监听 `127.0.0.1:6390`，开启 AOF 落盘至 `server/.cache/redis/`），服务退出时平滑收尾关闭；
- **分层分工**：用户、设备凭据、歌单、听歌时长热力图、搜索历史与搜歌缓存全部存入 Redis；大体积音频文件则直接以 LRU 配额落盘至 `server/.cache/files`。

---

## CI 发布与自检

### 自动化流水线（`.github/workflows/`）

| 工作流 | 触发条件 | 执行内容与策略 |
| --- | --- | --- |
| **`android-ci.yml`** | 修改 `lab/android/**` / PR / 手动 | 在 `ubuntu-latest`（JDK 17）上跑 `gradle assembleDebug`，产出 Debug APK 作为构建门禁 |
| **`server-ci.yml`** | Push / PR / 手动 | 在 `ubuntu-latest`（Python `3.11`）上依次运行 `compileall` 字节码编译、`scripts/check_imports.py` 依赖检查与 `pytest` 全量测试（**430** 个用例） |
| **`build.yml`** | `v*` Tag / 提交标题以 `v`·`release`·`发版`·`发布` 开头 / 说明含 `[release]` / 手动 | 1. **Apple**（`macos-15`）：运行 `xcodegen` 与 **44** 个 `swift test` 单测，产出 macOS Universal DMG 及 iOS / iPadOS 未签名 IPA<br>2. **Windows**（`windows-latest`，Node 22 + Rust stable）：同时编译 **`x64`** 与 **`arm64`** 双架构安装包及便携单文件<br>3. **发布与清理**：Actions 已升级兼容 Node 24（`checkout@v7` / `setup-node@v7` / `upload-artifact@v7` / `download-artifact@v8`），并集成 `ophub/delete-releases-workflows@main` 自动仅保留最近 **3 个 Release** 与 **3 天内 Workflow 运行记录** |

### 版本号与 Release 说明

版本号不再手写：**版本号 = 编译时间**（`build.yml` 在构建开始时用 UTC+8 时间生成），三段都是纯数字、无前导零，
Apple 的 `MARKETING_VERSION`、Tauri / `package.json` 的 semver、Windows NSIS 的版本资源都能直接吃；
**构建号 = 第几次构建**（直接取 Actions 运行编号，单调递增）：

| 名称 | 格式 | 示例 | 用途 |
| --- | --- | --- | --- |
| 版本号 | `年.MMDD.HHMM` | `2026.1206.2202` | App 内显示、`MARKETING_VERSION`、`tauri.conf.json`、Release 标签 `v2026.1206.2202` |
| 构建号 | Actions 运行编号 | `65` | 第几次构建；`CURRENT_PROJECT_VERSION`（CFBundleVersion），App 内显示成 `2026.1206.2225 (65)` |

Release 说明由 [`.github/scripts/release_notes.py`](.github/scripts/release_notes.py) 自动生成：
读上一个 Release 以来的提交（按修复 / 新增 / 优化 / 播放歌词 / 界面 / 构建 / 文档分类）、
上一版对比链接、以及 `dist/` 里真实产物的体积，输出「本次更新 + 提交明细 + 下载表格 + 安装步骤」。
同一个提交重复发版会得到不同版本号；同一分钟内重跑落在同一个 Release 上并覆盖资产。

### Release 发行产物清单

每次正式发布会在 GitHub Releases 生成以下 **8 个**构建产物：

| 平台与架构 | 产物文件名 | 说明与安装提示 |
| --- | --- | --- |
| **macOS**（Apple Silicon + Intel） | `tonicuisc-macos-universal.dmg` | Universal 通用二进制，ad-hoc 签名；首次打不开时执行 `xattr -cr /Applications/Tonicuisc.app` |
| **Android**（8.0+） | `tonicuisc-android.apk` | Kotlin + Compose 客户端；debug keystore 自签名，可直接安装（允许「安装未知来源应用」） |
| **iOS**（iPhone） | `tonicuisc-ios-unsigned.ipa` | 含 CarPlay 支持；未签名包，需使用 AltStore / SideStore / Sideloadly 或自签工具安装 |
| **iPadOS**（iPad） | `tonicuisc-ipados-unsigned.ipa` | 未签名包，需自签后侧载安装 |
| **Windows x64**（安装版） | `tonicuisc-windows-x64-setup.exe` | NSIS 安装程序；未购买商业代码签名证书，SmartScreen 弹窗点击「更多信息 → 仍要运行」 |
| **Windows x64**（便携版） | `tonicuisc-windows-x64-portable.exe` | 单文件便携运行，音频缓存写入同级 `temp/audio/` 目录 |
| **Windows ARM64**（安装版） | `tonicuisc-windows-arm64-setup.exe` | 针对 Snapdragon X / ARM64 Windows 设备原生编译的 NSIS 安装程序 |
| **Windows ARM64**（便携版） | `tonicuisc-windows-arm64-portable.exe` | 原生 ARM64 单文件便携运行 |

### 本地测试与运维验证脚本

```bash
# 1. 后端完整测试（24 个测试文件，430 个用例）与模块导入检查
cd server
python -m compileall -q tonicuisc_server
python scripts/check_imports.py
python -m pytest -q

# 2. Apple 核心包单元测试（4 个文件，44 个用例）
cd lab/apple
swift test

# 3. Windows 客户端编译验证
cd lab/win
npm run build
cd src-tauri && cargo build --offline
```

**附加运维与烟雾脚本（位于 `server/scripts/`）：**

- `python scripts/fetch_redis.py`：离线环境提前预下载指定平台（`--platform win|linux`）的 Redis 可执行文件；
- `python scripts/import_sqlite.py`：从早期的本地 SQLite 库无损迁移用户、设备、歌单与收藏至 Redis；
- `python scripts/smoke.py` / `smoke_api.py` / `smoke_db.py`：快速验证真实音源拉流、API 主链路及持久化层读写健康状态。

---

## 备注与已知限制

- **音质与可用性**：上游源主要提供标准 MP3 / FLAC 试听链接，如单曲因版权下架或临时抽风会导致直链 410 / 超时，请以实际返回为准；
- **个人非商用定位**：Apple 端暂无苹果开发者账号签名与上架计划，Windows 端未购置 EV 代码签名证书，均依赖自建侧载或本地放行信任。
