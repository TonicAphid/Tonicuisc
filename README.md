# Tonicuisc

自建全栈音乐服务与多端原生客户端——一条命令拉起 API、托管 Redis、内置网页播放器与自动 HTTPS。

> [!IMPORTANT]
> 本项目仅用于个人学习与私有自建服务；音频、封面、歌词等版权与可用性均取决于上游数据源，请遵守当地法律法规与各平台服务条款。

---

## 核心特性

### 服务端（`server/`）
- **单命令全栈托管**：`python -m tonicuisc_server` 自动拉起并管理本地 Redis、内置网页播放器（`/` 与 `/music`）与 Caddy 反向代理。
- **搜索与多级播放**：支持快速搜索、酷我单曲直解、失效自动兜底（含标准立体声校验）、优先 CDN 直链与服务端按需缓存/中转（支持 `Range 206` 与公网限速）。
- **增强歌词与高清封面**：支持酷狗 KRC 逐字时间轴、译文、拼音/罗马音与 QQ 音乐高清封面补全。
- **个人曲库与发现**：支持喜欢、收藏、历史、自建歌单（支持搜索与拖拽排序）、QQ 音乐公开歌单导入、听歌热力图以及私人「最近常听 / 每日漫游」。
- **设备级安全鉴权**：设备码配对 + 独立 `X-API-Key`（服务端仅存哈希）+ 账户密码 + 一次性恢复码，带分组限流保护。
- **运行时控制台与自动更新**：内置 `>` 交互控制台与 `update-bins` 命令（支持自动检查并替换托管的 Redis / Caddy / lego）。

### 多端客户端
| 客户端 | 技术栈与平台 | 主要特性 |
| --- | --- | --- |
| **Apple**（`lab/apple/`） | SwiftUI + `TonicKit`（iOS 18+ / iPadOS / macOS 15+ / CarPlay） | 适配 iOS 26 液态玻璃与 iOS 18 磨砂双材质；逐字动态歌词（译文/拼音独立徽章开关、偏移微调）；实时四频段音频音柱；边播边存与离线已缓存歌单；下一首播放、睡眠定时、柔音淡入淡出、CarPlay 与锁屏歌词 |
| **Windows**（`lab/win/`） | Tauri 2 + React + Rust（x64 / ARM64） | 本地 Axum 网关代理与零全量读取 Range 拖动；边播边存磁盘缓存；动态流光背景与逐字歌词；系统凭据库托管密钥 |
| **内置网页**（`webapp/`） | 原生 HTML / CSS / JS | 默认由 Python 进程同源托管，提供 `/` 落地页与 `/music` 网页播放器，支持 HttpOnly Cookie 会话自动续签 |

---

## 目录结构

```text
Tonicuisc/
├── server/          # FastAPI 后端、托管 Redis/Caddy/ACME、CLI 与 pytest 单测
├── lab/apple/       # Apple 原生客户端（iOS / iPadOS / macOS / CarPlay）
├── lab/win/         # Windows 桌面客户端（Tauri 2 + React + Rust）
├── webapp/          # 内置网页落地页与网页播放器静态资源
└── deploy/          # Caddy 模板、防火墙脚本、DDNS 与内网穿透说明
```

---

## 快速开始

### 1. 启动服务端

**Windows（PowerShell）：**
```powershell
cd server
.\start.ps1
```

**Linux / macOS：**
```bash
cd server
chmod +x start.sh
./start.sh
```

首次运行会自动创建虚拟环境、安装依赖并按需拉起本地托管 Redis。需要配置域名、端口、缓存上限或外置 Redis 时，将 `server/.env.example` 复制为 `server/.env` 并按注释修改即可。

### 2. 首次设备配对登录

1. 打开任一客户端，填入服务端地址（如 `https://music.example.com` 或局域网地址），获取 **6 位设备码**；
2. 在浏览器打开 `https://<你的服务端>/login` 输入设备码；
3. 首次使用设置用户名与密码并批准设备，**请妥善保存页面显示的一次性恢复码**；
4. 后续新设备在 `/login` 使用账号密码即可完成授权。

### 3. 本地构建客户端

**Apple（需 Xcode 与 XcodeGen）：**
```bash
cd lab/apple
xcodegen generate
open Tonicuisc.xcodeproj
```

**Windows（需 Node 22+ 与 Rust stable）：**
```powershell
cd lab/win
npm install
npm run tauri dev      # 开发运行
npm run tauri build    # 打包发布版
```

---

## 常用运维命令

在 `server/` 目录下可通过 `python -m tonicuisc_server <命令>` 执行本机管理（**服务启动后，在控制台 `>` 提示符里也支持输入全部命令**）：

| 命令 | 说明 |
| --- | --- |
| `devices` / `revoke <ID>` | 查看或吊销已登录设备 |
| `set-password <用户>` / `recovery-code <用户>` | 重置账户密码或生成新的恢复码 |
| `redis` / `clear-cache` / `cleanup` | 查看 Redis 状态、清搜索缓存、清理失效记录 |
| `update-bins [--check\|--force]` | 检查并自动更新托管的 Redis / Caddy / lego 至最新官方版本 |
| `caddy [选项]` / `acme [选项]` / `ddns [子命令]` | 管理 Caddy、DNS-01 证书签发与 DDNS 解析 |
| `cert <域名或IP>` | 生成局域网自签 HTTPS 证书 |
| `log on\|off` / `restart` / `q` | 控制台内开关请求日志、热重启或安全停机 |

---

## 部署与测试

- **HTTPS / 内网穿透**：默认支持 Caddy 自动反代与 DNS-01 证书；无公网环境可参考 `deploy/` 目录下的 `free-frp-relay.md`、`cloudflare-tunnel.md` 与 `open-firewall.ps1`。
- **运行服务端测试**：
  ```bash
  cd server
  python -m pytest -q
  ```
