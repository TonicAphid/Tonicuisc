# lab/win — Tauri Windows 桌面客户端实施方案

## 1. 概要

在 `lab/win` 新建一个独立的 Tauri 2 桌面客户端，面向 Windows，功能与 `lab/apple`（iOS 端）对齐：设备码/API Key 登录、推荐、搜索、列表（我喜欢 / 收藏 / 历史播放 + 我的歌单）、我的（账号 + 听歌热力图）、设置（服务器 / 播放模式 / 设备 / 关于）、播放器、逐字歌词、本地听歌上报。

- 前端：React 18 + TypeScript + Vite 6 + Fluent UI React v9（`@fluentui/react-components` / `@fluentui/react-icons`）+ Zustand + React Router hash 路由。
- 外壳：Tauri 2（Rust）。
- 视觉：Windows Fluent 原生感（Segoe UI Variable、Fluent 设计 token、圆角卡片、亚克力质感层），支持浅色 / 深色 / 跟随系统。
- 不改动现有服务端、Flutter 端、iOS 端、网页端代码；所有接口复用现有 FastAPI。

## 2. 现状分析

### 2.1 仓库结构

- `server/tonicuisc_server`：FastAPI + Redis；路由注册在 `api/app.py` 的 `create_app()`。
- `webapp/public/music`：零依赖网页播放器（`music.js` 约 2700 行），含完整的播放、歌词、列表、推荐、搜索、热力图实现，可作行为参考。
- `app`：Flutter 端；`lab/apple`：iOS/macOS 原生端（SwiftUI）。
- `lab` 下目前只有 `apple`，没有 Tauri / Rust / Node 工程。
- 根目录有 `.github/workflows` 的 apple 构建；本次不新增 CI（第一版手动构建验证）。

### 2.2 环境

- Node `v24`、npm 可用。
- Rust `stable-x86_64-pc-windows-msvc`（1.98）已安装，目标 `x86_64-pc-windows-msvc`。
- WebView2 Runtime 已安装（158.x）。
- `vswhere.exe` 存在（VS Build Tools 已安装），`cl` / `link` 不在当前 PATH；rustc 的 MSVC 目标会自行定位链接器。若报链接器错误，安装“使用 C++ 的桌面开发”工作负载后重试。
- `cargo-tauri` 未安装，统一用 npm 的 `@tauri-apps/cli`（`npm run tauri ...`）。

### 2.3 关键接口（全部已存在，无需改服务端）

鉴权：请求头 `X-API-Key: <api_key>`；除设备登录接口外都需要。

| 能力 | 接口 |
| --- | --- |
| 设备码开始 | `POST /api/device/start` `{user_code, poll_secret, name, device_id?}` → `{user_code, expires_in, login_path}` |
| 设备码轮询 | `POST /api/device/status` `{user_code, poll_secret}` → `{status, api_key?}`（`pending/approved/denied/expired/claimed`） |
| 当前账户 | `GET /api/me` → `device_id/device_name/username/user_id/created_at/last_seen` |
| 设备列表 / 吊销 | `GET /api/devices`；`DELETE /api/devices/{id}` |
| 健康检查 | `GET /health` |
| 搜索 | `GET /api/search?keyword&offset&limit&sources&refresh` → `{keyword,total,offset,has_more,elapsed,items}` |
| 搜索历史 | `GET /api/history?limit=` |
| 音源列表 | `GET /api/sources` |
| 推荐 | `GET /api/recommend?limit=&seed=` → `{items,source,pool}` |
| 直链 | `GET /api/url/{item_id}` → `{url, headers, ext}` |
| 音频代理 | `GET /api/stream/{item_id}`（支持 Range；`?relay=1` 跳过 302 直接回源） |
| 歌词 | `GET /api/lyric/{item_id}`（纯文本 LRC）；`?format=enhanced` → `{ready, lines:[{start,text,translation,roman,words:[{s,e,t,r}]}]}` |
| 列表摘要 | `GET /api/library/summary` → `{counts, like_ids, favorite_ids}` |
| 列表 | `GET /api/library/{kind}`；`POST` `{song_id}`；`DELETE /api/library/{kind}/{id}`；`DELETE /api/library/{kind}`（kind: `like/favorite/history`） |
| 播放历史 | `POST /api/library/history` `{song_id}` |
| 听歌上报 | `POST /api/listen` `{song_id, seconds}`（按设备限速 60 次/分钟） |
| 热力图 | `GET /api/stats/heatmap?days=365` → `{days,total_seconds,peak_seconds,streak_days,items:[{date:"yyyyMMdd",seconds}]}` |
| 歌单 | `GET /api/playlists`；`POST /api/playlists` `{name,description,public}`；`GET/PATCH/DELETE /api/playlists/{id}`；`POST /api/playlists/{id}/items` `{song_id}`；`DELETE /api/playlists/{id}/items/{song_id}` |

`Song` 字段（来自 `services/song_item.py` / `Song.swift`）：`id, source, source_label, root_source, name, singers, album, ext, duration, duration_s, file_size, cover_url, has_lyric`。

### 2.4 现有客户端可复用结论

- 登录流程、设备码格式（`XXXX-XXXX`）、轮询密钥语义见 `lab/apple/Sources/TonicUI/Features/Profile/DeviceLoginSheet.swift`。
- 播放上报采用“累计 delta，20~30 秒补报 + 暂停/切歌 flush”，iOS 端已实现。
- 歌词：先取纯文本，再每 2 秒轮询 enhanced，最多 6 次；逐字进度用 `words[].s/e`。
- 热力图：近半年 26 周、每天一格、12 小时封顶（iOS 端最新口径），播放中 10 秒轮询。
- 歌单：iOS 端已支持列表 / 新建 / 详情播放；本客户端额外补“添加到歌单 / 从歌单移除”的桌面右键菜单（服务端已支持）。

## 3. 总体架构

```text
React (WebView2)
  │  fetch  http://127.0.0.1:<port>/s/<token>/...
  ▼
Rust 本地网关 (axum, 仅监听 127.0.0.1, 随机端口 + 随机 token)
  │  注入 X-API-Key / 转发 Range / 处理重定向
  ▼
用户自建 Tonicuisc 服务端  →  /api/url → 音源 CDN
```

为什么必须走本地网关，而不是前端直接 fetch：

1. **CORS**：服务端没有为 `tauri://localhost` 放开跨域；网关代发可完全绕开。
2. **音频请求头**：`<audio>` 无法设置 `Referer/Cookie/X-API-Key`；网关解析 `/api/url` 后带 headers + Range 代理 CDN。
3. **密钥不落前端持久层**：API Key 由 Rust 写入 Windows 凭据管理器，前端拿不到长期密钥。

网关行为：

- 启动时绑定 `127.0.0.1:0`，生成 32 字节随机 token；只接受 `/s/<token>/...`。
- `/s/<token>/api/*`：透传方法/查询/JSON body，注入 `X-API-Key`，返回上游状态码与 JSON。
- `/s/<token>/health`：透传健康检查。
- `/s/<token>/audio/<song_id>`：先带 key 调 `/api/url/{id}` 拿到 `{url, headers}`（内存缓存 5 分钟），再用同一套 headers + 浏览器传来的 `Range` 请求 CDN；手动跟随 3xx（保留 Referer/Cookie，不依赖 reqwest 默认重定向）；返回 `206/200` 与 `content-type/content-length/content-range/accept-ranges`，body 用 `Body::from_stream` 流式转发。解析或直连失败时回退到 `/api/stream/{id}?relay=1`。
- 网关配置（base_url/api_key）可在运行时热更新。

Tauri 命令（`src-tauri/src/commands.rs`）：

- `gateway_info() -> {port, token}`
- `boot_state() -> {base_url, has_key, platform, os_version, app_version, device_name}`
- `set_base_url(url)`：校验 http/https，持久化到 `app_config_dir/settings.json`，更新网关。
- `save_api_key(key)`：写 Windows 凭据管理器（`keyring` 3，service=`com.tonicuisc.win`，user=`api_key`），更新网关。
- `clear_api_key()`：删除凭据并清空网关 key（退出登录）。
- `open_url(url)`：系统默认浏览器打开设备码登录页（`tauri-plugin-opener`）。
- `apply_window_theme(dark)`：设置原生标题栏深色（可选）。

密钥持久化：`base_url` 存 JSON；`api_key` 存 Windows 凭据管理器。凭据管理器不可用时降级为仅内存（本次会话有效），并在设置页提示。

## 4. 目录与文件计划

```text
lab/win/
├─ .gitignore
├─ package.json
├─ tsconfig.json / tsconfig.node.json
├─ vite.config.ts
├─ index.html
├─ src/
│  ├─ main.tsx
│  ├─ App.tsx                      # Provider + HashRouter + 启动引导
│  ├─ types.ts                     # Song/SearchPage/Playlist/Heatmap/Account/Device
│  ├─ styles/
│  │  ├─ tokens.css                # Fluent 色板/间距/圆角/字体 + 浅深色
│  │  └─ app.css                   # 布局、亚克力层、滚动条、播放器
│  ├─ lib/
│  │  ├─ gateway.ts                # invoke('gateway_info')、网关 base URL
│  │  ├─ api.ts                    # fetch 封装（X-Tuisc 语义、错误类、AbortSignal）
│  │  ├─ auth.ts                   # 设备码生成、start/status 轮询、手动 key 校验
│  │  ├─ audioEngine.ts            # 单例 HTMLAudioElement + 上报 + MediaSession
│  │  ├─ lyrics.ts                 # LRC / enhanced 解析、轮询
│  │  └─ format.ts                 # 时长、日期、热力图日期 key
│  ├─ stores/
│  │  ├─ session.ts                # 登录态、账户、服务器、主题、连接状态
│  │  ├─ player.ts                 # 队列/模式/进度/音量/当前歌词
│  │  ├─ library.ts                # 三个列表 + counts + 乐观红心
│  │  └─ toast.ts                  # 全局 InfoBar / Toast
│  ├─ components/
│  │  ├─ AppShell.tsx              # 侧栏 + 顶栏 + Outlet + PlayerBar + NowPlaying
│  │  ├─ Sidebar.tsx
│  │  ├─ SearchBar.tsx
│  │  ├─ SongRow.tsx               # 播放、红心、右键菜单（加入歌单）
│  │  ├─ SongList.tsx              # 通用列表 + 空/加载/错误态
│  │  ├─ PlayerBar.tsx
│  │  ├─ NowPlayingPane.tsx        # 右侧“正在播放”：封面 / 歌词 / 队列
│  │  ├─ LyricsPane.tsx
│  │  ├─ Heatmap.tsx
│  │  ├─ PlaylistPicker.tsx        # 右键“添加到歌单”对话框
│  │  ├─ CreatePlaylistDialog.tsx
│  │  ├─ LoginDialog.tsx           # 设备码 + 手动 API Key
│  │  └─ StateViews.tsx            # 骨架、空态、错误重试
│  └─ pages/
│     ├─ DiscoverPage.tsx
│     ├─ SearchPage.tsx
│     ├─ LibraryPage.tsx
│     ├─ LibraryKindPage.tsx
│     ├─ PlaylistPage.tsx
│     ├─ ProfilePage.tsx
│     └─ SettingsPage.tsx
├─ src-tauri/
│  ├─ Cargo.toml
│  ├─ build.rs
│  ├─ tauri.conf.json
│  ├─ capabilities/default.json
│  ├─ icons/…                      # 由 `npm run tauri icon` 从品牌 SVG 生成
│  └─ src/
│     ├─ main.rs
│     ├─ lib.rs                    # Builder、setup、插件、状态
│     ├─ gateway.rs                # axum 本地网关（API + 音频代理）
│     ├─ config.rs                 # settings.json + keyring
│     └─ commands.rs
└─ assets/icon.png                 # 品牌图标源文件（Apple App 图标）
```

## 5. 前端实现细节

### 5.1 启动引导（App.tsx）

1. `invoke('gateway_info')` 拿端口/token，初始化 `api` 基址。
2. `invoke('boot_state')`：拿到 `base_url / has_key / os_version / app_version / device_name`。
3. 有 `base_url` 就请求 `/health` 更新连接状态；有 key 就请求 `/api/me`：
   - 200 → 写入 session，进入主界面；
   - 401 → `clear_api_key()`，进入未登录态；
   - 网络失败 → 进入主界面但顶部 InfoBar 提示离线，可在设置重试。
4. 没有 `base_url` → 全屏“首次配置”页（设置服务器地址 + 登录），不允许直接进主界面。
5. 主题：读 localStorage `theme`，`system` 时监听 `prefers-color-scheme`。

### 5.2 布局（AppShell）

- 左侧 232px Fluent 侧栏：推荐 / 搜索 / 列表 / 我的，底部齿轮（设置）+ 连接状态圆点 + 服务器地址。
- 顶部 56px CommandBar：当前页标题 + 返回（子页）+ 页面操作（推荐页放大镜、列表页新建歌单、我的页设置/刷新）。
- 中部 `Outlet` 滚动区。
- 底部 76px PlayerBar：封面、标题/歌手、上一首/播放/下一首、进度条（可拖）、时间、音量、播放模式、歌词/队列开关（展开右侧 NowPlayingPane）。
- 右侧 360px NowPlayingPane（可收起，宽屏默认展开；窄屏以浮层出现）：封面 + 逐字歌词 + 队列 Tab。
- 亚克力层：`body` 底层主题渐变；卡片/侧栏/播放器 `background: color-mix(in srgb, var(--colorNeutralBackground1) 82%, transparent); backdrop-filter: blur(30px) saturate(140%)`。深浅色都提供实色回退。
- 键盘：Space 播放/暂停（输入框内不拦截）、Ctrl+F 聚焦搜索、Ctrl+←/→ 上一首/下一首、Esc 关闭对话框。

### 5.3 主题与 Fluent

- `FluentProvider` + `webLightTheme/webDarkTheme`，用 `createLightTheme/createDarkTheme` 覆盖品牌蓝色 ramp（贴近 `#0a6cf1`）。
- 字体栈：`"Segoe UI Variable Text", "Segoe UI", "Microsoft YaHei UI", system-ui, sans-serif`。
- 原生标题栏保留（`decorations: true`），窗口 1200×800，最小 1024×680；`apply_window_theme` 跟随主题切换标题栏深浅。
- Mica/亚克力：第一版用 CSS 亚克力层保证 Win10/Win11 一致；不启用需要透明窗口的原生 Mica（避免 Win10 黑窗），在设置里留“窗口材质：亚克力（默认）”占位。

### 5.4 网络层（lib/api.ts）

- `api.get/post/patch/delete(path, {query, body, signal})`，基址 `http://127.0.0.1:<port>/s/<token>`。
- 错误模型 `ApiError { status, detail }`；401 统一触发 `session.signedOut()`；429 读 `Retry-After` 提示。
- 所有请求 30s 超时；搜索/列表请求带 `AbortController`，切换页面自动取消。
- 不做本地缓存层；页面内状态 + store 即可。

### 5.5 登录（LoginDialog + lib/auth.ts）

- 设备码：字符集 `23456789ABCDEFGHJKLMNPQRSTUVWXYZ` 生成 `XXXX-XXXX`；`poll_secret` 用 `crypto.getRandomValues` 生成 32 hex。
- `POST /api/device/start`（带本机 `device_id` 以便复用时传入），`invoke('open_url', baseUrl + '/login?code=' + user_code)`。
- 每 2 秒 `POST /api/device/status`；`approved` → `invoke('save_api_key', api_key)` → `/api/me` → 关闭弹窗；`denied/expired/claimed` 停止并提示；弹窗关闭/切换页面停止轮询。
- 手动登录：输入 API Key → 先 `save_api_key` 再 `/api/me` 校验；失败则回滚并提示。
- 未登录时：推荐/搜索可浏览与播放；红心、列表、歌单、我的数据区域显示登录引导。

### 5.6 播放器（audioEngine + player store）

- 单例 `HTMLAudioElement`；`src = gatewayBase + '/audio/' + encodeURIComponent(song.id)`。
- 队列操作：`play(song, queue)`、`playAll(list)`、`next/prev`，模式 `sequential/repeatAll/repeatOne/shuffle`（与 iOS 相同）。
- 进度：`timeupdate` 节流到 4Hz 写入 store；拖拽进度条时先暂停跟随，松手 seek。
- 收听上报：`currentTime` 正增量累加（忽略 seek 跳变），每 20 秒 `POST /api/listen`；暂停、切歌、页面关闭时 flush；切歌时 `POST /api/library/history`。
- Media Session：`navigator.mediaSession.metadata` + `play/pause/nexttrack/previoustrack/seekto` 处理，接入 Windows 媒体键；失败不阻塞。
- 播放失败：Toast + 自动跳过下一首（连续失败 3 首停止）。

### 5.7 歌词（LyricsPane）

- 打开歌曲后立即 `GET /api/lyric/{id}`（纯文本），同时轮询 enhanced（2 秒 × 6 次）。
- 解析：
  - LRC：`[mm:ss.xx]` 多时间戳行；
  - enhanced：`lines[].start`（秒）、`text/translation/roman`、`words[].s/e`（毫秒）。
- 显示：当前行高亮 + 字号放大，其余行弱化；逐字用 `currentTime*1000` 落在 `s..e` 内的词着色。
- 滚动：容器 `scrollTop` 将当前行居中（`scrollTo({behavior:'smooth'})`）；用户 `wheel`/`touchmove` 时暂停跟随 3 秒并降低其余行透明度；点击某行 seek 到该行 `start` 并恢复跟随。
- 只有一条滚动来源：浏览中播放只更新高亮，不写滚动位置，避免 iOS 上出现过的“打架”。

### 5.8 页面

**推荐 `/discover`**：`GET /api/recommend?limit=30`；顶部“今天听点什么”卡片 + “换一批” + “播放全部”；SongRow 列表；顶部放大镜跳搜索；空态/错误重试。

**搜索 `/search`**：顶栏搜索框（Enter/按钮触发）、最近搜索（localStorage，最多 10 条，可清空）、结果头显示“N 首 · 用时 x.xx 秒”、滚动到底自动续页（offset + has_more）、红心。

**列表 `/library`**：三宫格方块（我喜欢 / 收藏 / 历史播放，显示数量）；下方“我的歌单”列表（名称、数量、公开/私密、最近更新）；右侧“+”新建歌单；未登录显示登录引导。方块进入 `/library/:kind`，歌单进入 `/playlists/:id`。

**列表详情 `/library/:kind`**：通用 SongList（播放、红心、右键加入歌单）；历史播放支持“清空”。

**歌单详情 `/playlists/:id`**：`GET /api/playlists/{id}`；头部名称/简介/数量/公开状态 + 播放全部；SongRow；右键“从歌单移除”（`DELETE .../items/{song_id}`）；空态。

**我的 `/profile`**：账号卡片（渐变头像、用户名、设备名、加入时间、退出登录、未登录则登录按钮）；听歌热力图卡片：
- `GET /api/stats/heatmap?days=200`，26 周 × 7 天网格，颜色按单日秒数 / 12 小时分 5 档；
- 统计：总时长（账户累计）、今天、连续天数、单日最多；
- 播放中每 10 秒静默刷新（`document.visibilityState === 'visible'` 且 `isPlaying`），页面隐藏/暂停时不轮询；
- 脚注：“累计按账户统计，包含其他已登录客户端；播放中约每 20 秒同步一次”。
- 右上角齿轮进 `/settings`。

**设置 `/settings`**：服务器地址输入 + 应用（`set_base_url`）+ 测试连接（`/health` 延迟）；API Key 登录/清除；播放模式；主题（跟随系统/浅/深）；设备列表（`GET /api/devices`，本机标记，吊销需确认）；关于（版本、平台、服务器地址）。

### 5.9 右键“添加到歌单”

- SongRow 右键菜单：播放 / 下一首播放 / 喜欢 / 添加到歌单。
- `PlaylistPicker` 拉 `/api/playlists`，选择后 `POST /api/playlists/{id}/items`；已存在的歌显示勾选并可移除；新建歌单入口复用 `CreatePlaylistDialog`。

## 6. 配置与构建

### 6.1 package.json 脚本

```json
{
  "scripts": {
    "dev": "vite",
    "build": "tsc -b && vite build",
    "preview": "vite preview",
    "tauri": "tauri",
    "tauri:dev": "tauri dev",
    "tauri:build": "tauri build"
  }
}
```

### 6.2 依赖

- 前端：`react@18`、`react-dom@18`、`react-router-dom@6`、`zustand@5`、`@fluentui/react-components@9`、`@fluentui/react-icons@2`、`clsx`。
- 前端开发：`typescript@5`、`vite@6`、`@vitejs/plugin-react`、`@types/react`、`@types/react-dom`、`@tauri-apps/cli@2`、`@tauri-apps/api@2`、`@tauri-apps/plugin-opener@2`。
- Rust：`tauri@2`、`tauri-plugin-opener@2`、`serde`、`serde_json`、`tokio`、`axum@0.8`、`reqwest@0.12`（`stream` feature）、`bytes`、`rand`、`keyring@3`（`windows-native`）、`http`。
- `tauri.conf.json`：`productName=Tonicuisc`、`identifier=com.tonicuisc.win`、`frontendDist=../dist`、`devUrl=http://localhost:1420`、`beforeDevCommand=npm run dev`、`beforeBuildCommand=npm run build`、窗口 `1200×800`（最小 `1024×680`、居中）、`bundle.targets=["nsis"]`。
- CSP：`default-src 'self'; img-src 'self' data: https: http:; media-src 'self' http://127.0.0.1:* http: https:; connect-src 'self' ipc: http://ipc.localhost http://127.0.0.1:* ws://localhost:1420 http://localhost:1420; style-src 'self' 'unsafe-inline'; script-src 'self'`。
- 白名单：`core:default`、`opener:default`、`opener:allow-open-url`。
- 图标：`assets/icon.png` 直接用 Apple 端生成的 App 图标（1024×1024），执行 `npm run tauri icon assets/icon.png` 生成全平台图标。

### 6.3 实施顺序

1. 脚手架：Vite + React + TS + Tauri 初始化、目录、配置、图标。
2. Rust：config/keyring/commands/gateway，`cargo check`。
3. 前端基础：tokens/布局/路由/网关封装/Toast/启动引导。
4. 登录 + 设置（先保证能连上并登录）。
5. 播放器 + 网关音频链路 + 上报 + MediaSession。
6. 推荐 / 搜索 / 列表 / 歌单。
7. 我的 + 热力图 + 歌词面板。
8. 交互打磨（右键菜单、快捷键、空态/错误态、深浅色）。
9. 构建验证：`npm run build`、`cargo check`、`npm run tauri build`（失败则先定位工具链）。

## 7. 假设与决策

1. **不做服务端改动**；所有能力走现有 API。
2. 前端用 React 18 + TS + Vite，组件库用 Fluent UI React v9；不引入 Redux / React Query。
3. 所有 HTTP（含音频）经 Rust 本地网关，解决 CORS、鉴权头和 CDN Referer/Cookie；网关只监听 `127.0.0.1` 且路径带随机 token。
4. API Key 存 Windows 凭据管理器；`base_url` 存 `app_config_dir/settings.json`。
5. 播放用 WebView2 的 `HTMLAudioElement`，不引入原生音频解码；媒体键走 Media Session。
6. 视觉为 Fluent 原生感 + CSS 亚克力层；原生 Mica 第一版不启用（避免 Win10 透明窗口问题），后续可作为增强。
7. 与 iOS 对齐外，额外提供“添加到歌单 / 从歌单移除”右键菜单（服务端已有接口，桌面端更自然）。
8. 不新建 README；构建与使用说明放在最终回复中。
9. UI 文案和代码注释使用中文；变量/文件名用英文。
10. 不新增 CI，第一版本地构建验证；后续可加 `windows.yml`。

## 8. 风险与处理

| 风险 | 处理 |
| --- | --- |
| MSVC 链接器不在 PATH | 先用 `cargo check` 验证；失败则提示安装/修复 VS Build Tools（C++ 桌面工作负载）。 |
| CDN 直链需要 Referer/Cookie，且重定向会丢 header | 网关手动跟随 3xx 并保留 headers；仍失败则回退 `/api/stream/{id}?relay=1`。 |
| WebView2 对本地 HTTP 音频的 Range 支持 | 网关完整转发 `Range` 并返回 `206` + `Content-Range`；用真实歌曲验证拖动进度条。 |
| CORS / CSP 阻断 | 全部流量走 `127.0.0.1` 网关；CSP 显式放行 `http://127.0.0.1:*` 与 `media-src`。 |
| 设备码轮询泄漏或并发 | 单飞轮询任务，关闭弹窗/切换页面即取消；`poll_secret` 只放请求体。 |
| Fluent UI 包体较大 | 只从 `@fluentui/react-components` 具名导入；Vite 自动 tree-shake，必要时按页拆分。 |
| 热力图“看起来不动” | 播放端 20 秒补报 + 我的页 10 秒静默轮询 + “今天”指标；接受 10~30 秒延迟，不做每秒刷新。 |

## 9. 验证清单

自动/命令验证：

- `npm install` 成功。
- `npm run build`（tsc + vite）无错误。
- `cd src-tauri && cargo check` 通过。
- `npm run tauri build` 产出 NSIS 安装包（或在链接器问题上给出明确原因）。

手动验收（服务端用仓库 README 的启动方式）：

1. 首次启动进入服务器配置页；填错地址有错误提示，填对后连接状态变绿。
2. 设备码登录：显示 `XXXX-XXXX`，浏览器打开 `/login?code=...`，批准后自动登录并显示用户名/设备。
3. 推荐页加载、换一批、播放全部；搜索关键词、翻页、最近搜索。
4. 播放：出声、拖动进度、音量、暂停/继续、上一首/下一首、四种播放模式；媒体键可用。
5. 歌词：逐行高亮、逐字填充、滚轮翻看后 3 秒回位、点击行跳转，无“打架”。
6. 列表：三个方块数量正确；喜欢/收藏/历史可打开、红心可切换且失败回滚；历史清空。
7. 歌单：新建、进入、播放全部、右键加入/移除歌单。
8. 我的：账号信息正确；热力图 12h 分档、今天数值在播放时 10~30 秒内增长；退出登录后数据区变为登录引导。
9. 设置：改服务器地址即时生效；测试连接；设备列表与吊销；主题切换与重启后保持。
10. 窗口缩放至最小尺寸不破版；深浅色都检查一遍。

## 10. 交付说明

完成后向用户汇报：`lab/win` 位置、启动命令（`npm run tauri dev`）、构建命令（`npm run tauri build`）、依赖的本地服务端启动方式、以及本次未做项（原生 Mica、自动更新、安装包签名）。
