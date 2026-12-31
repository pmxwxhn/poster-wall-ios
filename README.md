# 影视中心（PosterWall iOS）

A native SwiftUI client for a self-hosted personal media poster wall — LAN & remote access.

自建个人媒体海报墙「影视中心」的 iOS 原生客户端，基于 SwiftUI，直接复用服务端已有的静态数据与接口，无需改动后端。首次打开会自动探测局域网与公网站点，连通后再提示登录，登录成功进入主页面。

---

## 界面结构（V0.0.4 起）

底部 Tab 导航，使用系统 `Tab` API，在 iOS 26/27 上自动采用系统 Liquid Glass 玻璃材质底栏：

| Tab | 内容 |
|---|---|
| 海报墙 | 默认按**评分人数**排序的海报网格，搜索 / 筛选 / 排序 / 详情 |
| 演员 | 演员头像墙，点击进入该演员作品 |
| 收藏 | 我的收藏网格 + 片单管理 |
| 设置 | 连接入口、账号、画质、Face ID、关于（版本号） |

版本记录见 [CHANGELOG.md](CHANGELOG.md)。

## 特性

- **海报墙**：`LazyVGrid` 网格、分页加载、下拉刷新、全文搜索（番号 / 演员 / 片商 / 标题 / 题材）
- **筛选与排序**：演员、年份、清晰度、版本、入库状态、片商、评分 / 人数 / 发行日 / 最新入库 / 随机
- **详情**：竖横封面切换、简介、演员、题材、版本列表与 ed2k 复制、截图长图浏览、预告片 HLS
- **播放**：`AVPlayer` 全屏播放，支持 Range 拖动与多源切换
- **账号同步**：收藏与片单服务端同步，凭据仅存 Keychain
- **双入口**：启动时并发探测局域网与公网地址，局域网优先；支持手动锁定或自定义地址
- **离线体验**：静态 JSON 与封面本地缓存，按 `manifest.json` 版本号失效；提供「节省流量」档
- **隐私**：可选 Face ID 启动锁；ATS 仅开放本地网络例外

## 服务端接口依赖

App 不内置任何媒体数据，只读取你自己的海报墙服务：

| 路径 | 用途 |
|---|---|
| `/wall-data/manifest.json` | 数据版本号与统计 |
| `/wall-data/index.json`、`actors.json`、`covers.json`、`detail.json` | 作品索引、演员、封面元数据、详情 |
| `/wall-thumbs/`、`/wall-thumbs-big/`、`/wall-avatars/`、`/wall-fanart/` | 缩略图、大图、头像、本地截图 |
| `/api/wall/login`、`/api/wall/state`、`/api/wall/fav`、`/api/wall/playlists` | 账号、收藏、片单 |
| `/api/wall/stream/:code?i=N` | 流式播放代理 |
| `/api/wall/trailer/:code` | 预告片 HLS |

局域网默认连接 `http://192.168.x.x:8730`，公网入口已预置为 `http://zhouzq.asia:8899`（口令网关转发），也可在 App 设置中粘贴其他隧道地址或自定义地址。

## 远程访问

App 启动时会并发探测局域网与公网，局域网优先、不通自动切公网。外网首次使用只需在「设置」中输入只读账号与访问口令登录，之后凭据保存在设备 Keychain 自动续登。公网播放走服务端流式代理，建议开启「节省流量」档以减少上行带宽消耗。

## 构建

### GitHub Actions（推荐，无需 Mac）

Push 到 `main` 或手动触发 **Build PosterWall iOS** 工作流，macOS Runner 用 `xcodebuild build`（缓存 DerivedData + 还原源文件 mtime 做增量编译）构建未签名 IPA，并自动：

- **固定免登录下载地址（推荐）**：https://github.com/pmxwxhn/poster-wall-ios/releases/download/ios-latest/PosterWall.ipa
  （每次成功构建覆盖滚动 Release `ios-latest` 里的 `PosterWall.ipa`，Release 页：https://github.com/pmxwxhn/poster-wall-ios/releases/tag/ios-latest ）
- 构建产物工件：`PosterWall-IPA`
- 失败时额外上传 `xcodebuild-log` 工件，便于定位编译问题

本机也可一键取最新 IPA（无需登录）：

```bash
python scripts/get_ipa.py          # 下载到 build/latest/PosterWall-<版本>-<build>.ipa（并同步 PosterWall.ipa）
python scripts/get_ipa.py --wait   # 先等最新一次构建跑完再下载
```

### 本地 Xcode

用 Xcode 15+ 打开 `PosterWall.xcodeproj`，选择 Team 签名后连真机 Run；或用命令行：

```bash
xcodebuild -project PosterWall.xcodeproj -scheme PosterWall \
  -configuration Release -sdk iphoneos \
  CODE_SIGNING_ALLOWED=NO clean archive
```

## 安装到 iPhone

Actions 产出的 IPA 为**未签名**包，需用你自己的 Apple ID 签名侧载：

- Windows：Sideloadly / 爱思助手导入 IPA，填 Apple ID 签名安装
- macOS：AltStore 或 Xcode 设备管理器安装
- 免费 Apple ID 签名有效期 7 天，到期重新签名即可；加入 Apple Developer Program 后可通过 TestFlight 长期分发

> 本项目面向个人自建媒体库，无法上架 App Store，请仅用于个人合法内容。

## 安全与隐私

- 源码不包含任何账号、口令、Cookie 或媒体文件；登录凭据只保存在设备 Keychain
- 远程访问建议配合只读网关与访问口令，并为不同分享对象分配独立只读账号
- 公开仓库的 Actions 日志所有人可见，请勿在提交或日志中写入口令与私有域名

## 目录结构

```
PosterWall/
├─ .github/workflows/ios-build.yml   # GitHub Actions 自动编译
├─ PosterWall.xcodeproj/             # Xcode 工程与共享 Scheme
└─ PosterWall/
   ├─ PosterWallApp.swift            # 入口、Face ID 锁
   ├─ Info.plist                     # ATS 本地网络例外
   ├─ Core/
   │  ├─ APIClient.swift             # 双入口探测、会话、封面 URL 生成
   │  ├─ WallStore.swift             # 数据加载、缓存、筛选排序、收藏片单
   │  ├─ Models.swift                # 容错 JSON 模型
   │  └─ Keychain.swift              # 凭据存储
   └─ Views/                         # 海报墙、详情、筛选、设置、播放、截图、片单
```
