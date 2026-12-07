# lab/apple —— Tonicuisc 原生 Apple 客户端

用 Swift + SwiftUI 重写的 macOS / iOS / iPadOS 客户端骨架，直接对接仓库里那个
FastAPI 后端（`server/tonicuisc_server`）。这是**基础框架**：分层、导航、网络、
登录、播放这些「地基」已经通到能用，业务页面只搭了推荐 / 列表 / 我的三个。

## 平台

| 平台 | 最低版本 |
| --- | --- |
| iOS | 18.0 |
| iPadOS | 18.0 |
| macOS | 15.0 |

> macOS 的版本号是独立走的：和 iOS 18 一起发布的是 macOS 15（Sequoia）。
> 「macOS 18」这个版本不存在，写进 `MACOSX_DEPLOYMENT_TARGET` 会直接编译失败，
> 所以这里按 macOS 15 定基线。

## 结构

```
apple/
├── Package.swift                 三端共享的本地 Swift Package（TonicKit）
├── project.yml                   XcodeGen 工程描述（3 个 App target + 单测）
├── Sources/
│   ├── TonicCore/                纯逻辑：能单测，不认识 SwiftUI
│   │   ├── Models/               Song / SearchPage / Library / Lyrics / Account / DeviceAuth
│   │   ├── Networking/           APIClient（URLSession）+ TonicAPI（类型化门面）
│   │   ├── Auth/                 CredentialStore（Keychain）/ DeviceLogin（设备码状态机）
│   │   ├── Player/               PlaybackQueue（纯逻辑）/ AudioPlayer（AVPlayer）/ NowPlaying
│   │   ├── Storage/              ServerAddress / Preferences
│   │   └── Support/              AppInfo / Log / TimeFormat / DeviceName
│   ├── TonicDesign/              设计令牌：颜色、字号、间距、卡片修饰器
│   └── TonicUI/                  SwiftUI 界面 + 会话装配
│       ├── AppSession.swift      组合根：把 api / 播放器 / 登录 / 两个列表模型装起来
│       ├── AppShell.swift        自适应外壳（分栏 or 标签页）
│       ├── Features/             Discover / Search / Library / Profile / Settings / Player
│       └── Components/           SongRow / AsyncCover / 空状态
├── Apps/
│   ├── Shared/PlaybackCommands.swift   菜单栏 / 外接键盘的播放快捷键
│   ├── iOS/                      @main + Info.plist（iPhone，TARGETED_DEVICE_FAMILY = 1）
│   ├── iPadOS/                   @main + Info.plist（iPad，= 2）
│   └── macOS/                    @main + Info.plist + 沙箱 entitlements
└── Tests/TonicCoreTests/         播放队列 / 解码容错 / 地址规范化 / 设备码
```

依赖方向单向：`TonicUI → TonicDesign → TonicCore`。Core 里出现 `import SwiftUI`
就说明分层漏了。

## 跑起来

需要一台装了 Xcode 16+ 的 Mac（Windows 上写不了 SwiftUI）。

```bash
# 1. 生成工程
brew install xcodegen        # 只需一次
cd lab/apple
xcodegen generate
open Tonicuisc.xcodeproj     # 选 scheme，在 Signing 里选自己的 Team

# 2. 起后端
cd ../../server
python -m tonicuisc_server

# 3. 打开 App →「我的」→ 右上角「设置」→ 服务器
#    模拟器：127.0.0.1:8000    真机：电脑的局域网 IP，例如 192.168.1.10:8000
```

只想跑逻辑单测，不用工程文件：

```bash
cd lab/apple && swift test
```

只想看包能不能编译：Xcode → File → Open → 选 `Package.swift`。

## 已经能用

- **一套界面三个平台**：iPhone / 窄窗口 → 底部 Tab；iPad / macOS → 侧栏分栏
  （判断依据是 `horizontalSizeClass`，不是设备类型，所以转屏、分屏会自适应）
- **推荐**：服务端按全局收听热度随机打散，下拉或「换一批」刷新；右上角放大镜进搜索
- **搜索**：关键词、首屏 30 条 + 滚动续页、显示服务端耗时、红心、最近搜索（本地）
- **列表**：我喜欢 / 收藏 / 历史播放三个方块 + 我创建的歌单；写操作走乐观更新，失败回滚；歌单封面取第一首歌，歌单左滑可删除 / 置顶，歌单里的歌左滑可从歌单删除
- **歌单导入**：把 QQ 音乐公开歌单的分享链接粘进「列表」页的导入面板，服务端后台逐首匹配音源并建成新歌单；进度、取消和没匹配上的曲目都在面板里
- **我的**：账号卡片（登录状态 / 设备 / 退出）与听歌热力图
- **设置**：服务器地址（带格式校验与连接测试）、播放模式、设备吊销、版本信息
- **播放**：`/api/url` 直链 → 失败自动回退 `/api/stream` 中转；四种播放模式；
  进度条；iOS 锁屏 / 控制中心控制与后台播放
- **单测**：9 个队列用例（边界、模式切换、随机覆盖）+ 解码容错 + 地址规范化

## 自动发版

`.github/workflows/apple-release.yml` 就在本目录里，**默认这个目录会成为独立仓库的根**
（Package.swift / project.yml / Sources / Apps 都在根上，workflow 里的路径也按这个前提写）。

- **触发**：push 到 main 且 `Sources / Apps / Tests / Package.swift / project.yml` 有改动
- **版本号**：取现有 `v0.0.*` 里最大的 +1，tag 和 Release 标题都用它
  —— 新仓库里没有历史 tag，所以第一个版本就是 `v0.0.1`
- **产物**：`tonicuisc-macos-universal.dmg`（arm64 + x86_64 通用，ad-hoc 签名）；
  未签名 ipa 是 `continue-on-error` 的一步，挂了不影响发版
- **门禁**：`swift test` 不过、或 iOS / iPadOS 任一 target 编不过，就不发版
- **跳过某次**：提交信息里带 `[skip release]`（只停这个 workflow，不像 `[skip ci]` 那样全停）
- **只验证不发版**：Actions 页面手动触发并勾 `dry_run`；PR 也只会构建、不会发版

## 拆成独立仓库

主仓库的 `.gitignore` 里 `/lab/` 是整条忽略的（试验田，不入库），所以这里**没有 git 历史**，
`git subtree split` 之类的办法不管用——直接把整个目录搬出去、重新初始化：

```bash
cp -R lab/apple ~/Projects/tonicuisc-apple
cd ~/Projects/tonicuisc-apple

git init -b main
git add -A
git commit -m "init: Apple 客户端基础框架"
git remote add origin git@github.com:<你>/tonicuisc-apple.git
git push -u origin main
```

推上去之后 GitHub 会自动认到 `.github/workflows/apple-release.yml`，而这次 push 本身
就命中了 `Sources/**` 的路径过滤，所以第一次就会发出 `v0.0.1`。

注意 `project.yml` 是工程文件的源、`.xcodeproj` 是生成物（已在 `.gitignore` 里），
CI 上会 `xcodegen generate` 现生成。

## 播放取址顺序

一首歌的地址按这个顺序找，前一步成功就不走后面：

1. **本机缓存**（`Caches/AudioCache`）——断网也能放，秒开
2. **服务端缓存** `/api/cache/{id}`——自己服务器存好的整首，不用解析直链，也不怕 CDN 链接过期
3. **直链** `/api/url` → CDN——服务端没存过这首歌时走这里
4. **中转** `/api/stream?relay=1`——直链也挂了才用

> 顺序取决于部署：服务器出口够（比如这台 200 Mbps 上传），服务端缓存排前面更稳；
> 只有 3 Mbps 之类的小水管才该把直链放前面——那时瓶颈就是服务器本身。

边听边存跟着 1、2、3 走（第 4 步不存，免得同一首歌走两遍出口带宽）。

## 还没做（按优先级）

1. 歌单 / 推荐 / 听歌热力图（`/api/playlists`、`/api/recommend`、`/api/stats/*`）
2. 主动离线下载（现在只有「听过就存」的边听边存，没有「提前下载整张歌单」）
3. 封面磁盘缓存（现在 `CoverImages` 只有 NSCache 内存缓存）
4. macOS 菜单栏 Now Playing、本地化资源

## 几个刻意的取舍

**为什么是 3 个 target 而不是 1 个 universal**
需求就是三端独立。代价是 iOS / iPad 两份 target 几乎一样。真要合并：
`TARGETED_DEVICE_FAMILY` 改成 `"1,2"`、删掉一个 target 即可，界面代码一行不用动
——布局本来就只看 size class，不看 idiom。

**为什么语言模式钉在 Swift 5**
Swift 6 的严格并发会让 `@Observable` + SwiftUI 的默认值初始化到处报隔离错误
（`@State private var session = AppSession()` 这类）。框架阶段先不引这层噪音。
迁移清单：① `@Observable` 类的 init **不要**标 `nonisolated`——存储属性在非隔离上下文
里写不了，这条已经被 CI 打回来过一次；② 播放器没有 `deinit`，清理统一走 `teardown()`；
③ `MainActor.assumeIsolated` 的几处回调可以换成显式 `Task { @MainActor in }`。

**为什么不用 Alamofire / 第三方播放器**
后端只有一个 JSON 接口集，`URLSession` + `AVPlayer` 够用。少一个依赖少一处升级风险。

**凭证只进 Keychain**
`X-API-Key` 是长期凭证，UserDefaults 是明文 plist，备份/越狱都能翻出来。
`CredentialStore` 抽了协议，单测和预览用内存实现。

**ATS 目前放开 http**
自建服务端常见 `http://192.168.x.x:8000` 和自签证书，ATS 默认会直接拦掉，
所以三个 Info.plist 都开了 `NSAllowsArbitraryLoads`。**上架前必须收紧**：
换 HTTPS，或改成只对具体域名开 `NSExceptionDomains`。

**AVPlayer 带请求头靠的是未公开的 `AVURLAssetHTTPHeaderFieldsKey`**
音源 CDN 常校验 `Referer`，`/api/stream` 也要求 `X-API-Key`，而 `AVPlayer` 没有
公开的「带自定义头播放」接口。现在用的是社区通用多年的那个 asset option；
如果某个系统版本上失效，退路是本地起一个反代（把 key 加在代理侧），或者上
`AVAssetResourceLoaderDelegate`。改动点只集中在 `AudioPlayer.load(_:headers:)`。

**「有结论才返回」的接口要按轮询写**
`/api/lyric?format=enhanced` 和 `/api/covers` 在服务端没抓完时返回
`ready: false`，客户端过两秒再问。别当成「一次请求没数据就是没有」。

## 约定

- 颜色 / 字号 / 间距只写在 `TonicDesign`，视图里不出现魔法数字
- 后端路径只出现在 `TonicAPI`，接口改名改一处
- 模型解码一律走 `KeyedDecodingContainer` 的容错扩展：Python 那边字段可能是
  字符串也可能是数字，缺字段不能导致整页空白
- 提交前把 `project.yml` 和源码一起改，工程文件是生成物（已在 `.gitignore`）
