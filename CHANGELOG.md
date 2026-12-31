# 更新日志 · Changelog

本项目采用三段式版本号递增：**每次改动都必递增版本号，并同步更新本文件**。
规则：`MARKETING_VERSION` 按 `0.0.9 → 0.0.10 → 0.0.11 …`（第三位逢 10 进位，不再停留在 0.0.9）；`CURRENT_PROJECT_VERSION`（build 号）同步 +1。
版本号写在 `PosterWall.xcodeproj/project.pbxproj` 的 `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`，App 内「设置 → 关于」可查看。

---

## V0.0.14 — 2027-01-01

### 播放器加载提示分层（build 28 · 暂停续播不再显示「首次播放」文案）
- **区分首次加载与再次加载**：`PlayerModel` 记录本次运行已播放过的片源（`seenSourceKeys`），新增 `loadHint`：
  - 该片源第一次播放 → 「首次播放需连接 NAS，请稍候」
  - 再次播放（重试 / 关闭后重新打开 / 从历史进度续播）→ 「正在继续上次的播放进度…」或「正在连接片源…」
  - 拖动进度跳出已生成区间 → 「正在定位到目标位置…」
- **缓冲状态单独提示**：已就绪但等待数据时（暂停后续播、拖动后重新缓冲）全屏中央 / 小窗均显示小转圈 +「缓冲中…」，不再出现加载框与首次提示；全屏控制层收起时才显示缓冲浮层（控制层展开时由中央提示接管，避免两层叠加）
- **失败重试不再回到片头**：`retry()` 在 HLS 模式下从当前位置（`currentTime - 1`）重新开会话续播，而不是从 00:00 重来
- 版本号 V0.0.14（build 28）


## V0.0.13 — 2027-01-01

### 构建流程优化（build 27 · mtime 还原让缓存真正生效）
- 实测仅缓存 DerivedData 仍会全量重编（约 3m10s）：fresh checkout 把所有源文件 mtime 刷成当前时间，Xcode 判定全部过期
- 新增 `scripts/xcode_mtime_sync.py`：构建后记录每个跟踪文件（`PosterWall/**` + `project.pbxproj`）的 sha256 与原 mtime 到 `build/dd/source-manifest.json`；下次恢复缓存后，对内容未变的文件还原上次 mtime（Xcode 跳过），内容变化的文件保留新时间（只重编改动文件）
- workflow 在 Restore cache 后执行 `restore`、构建成功后执行 `record`（随缓存保存）
- 版本号 V0.0.13（build 27）


## V0.0.12 — 2027-01-01

### 构建流程优化（build 26 · 真正增量编译）
- 实测 `xcodebuild archive` 即使命中 DerivedData 缓存仍耗时 2m10s（archive 动作默认做 clean build，缓存起不到作用）；改为 `xcodebuild build`（`-destination 'generic/platform=iOS'`，无 clean）+ 直接从 `build/dd/Build/Products/Release-iphoneos/PosterWall.app` 取产物打包 IPA，实现真正增量编译
- 其余同 V0.0.11（DerivedData 缓存、滚动 Release `ios-latest` 固定免登录下载、`scripts/get_ipa.py`）
- 版本号 V0.0.12（build 26）


## V0.0.11 — 2027-01-01

### 构建流程优化（build 25 · 增量构建 + 固定免登录下载）
- **GitHub Actions 增量构建**：用 `actions/cache@v4` 缓存 `DerivedData`（`build/dd`，key 按 Swift 文件/project.pbxproj 哈希，`restore-keys` 回退到上一次缓存），去掉 `clean`，只清 xcarchive/ipa 产物；后续只编译改动文件
- **固定免登录下载地址**：每次成功构建自动把 IPA 发布到滚动 Release `ios-latest`（覆盖同一个 `PosterWall.ipa`）：
  `https://github.com/pmxwxhn/poster-wall-ios/releases/download/ios-latest/PosterWall.ipa`
  （Release 页 `/releases/tag/ios-latest`；历史版本仍保留在 Actions Artifacts）
- **本机一键取包脚本**：新增 `scripts/get_ipa.py`（`--wait` 等当前构建完成，自动下载最新 IPA 到 `build/latest/PosterWall-<版本>-<build>.ipa` 并同步 `PosterWall.ipa`；纯标准库、无需登录 token）
- workflow 增加 `permissions: contents: write`、读取 App 实际版本号并写入 Job Summary
- 版本号 V0.0.11（build 25）


## V0.0.10 — 2026-12-31

### 版本号规范（build 24）
- 纠正此前把多次迭代都挂在 V0.0.9 下的问题：自本次起每次迭代递增 `MARKETING_VERSION`（0.0.9 → 0.0.10 → 0.0.11…），build 号同步递增
- 本次无功能改动，仅版本号 V0.0.10（build 24），用于验证 App 内「设置 → 关于」显示已从 0.0.9 进位为 0.0.10
- 版本号 V0.0.10（build 24）


## V0.0.9 — 2026-12-31

### 修复（build 23 · 公网播放 / 演员头像 / 下拉刷新 / 顶栏玻璃 / 继续播放 / 底栏整条隐藏）
- **公网播放失败 CoreMediaErrorDomain -12881**：根因是 HLS 播放列表/分段被送进了 `StreamResourceLoader`（自定义 `pwstream://` scheme）；AVFoundation 不允许 HLS 走资源代理（只允许自定义 scheme 填 m3u8 本身，分段必须直连），否则直接报 -12881。现 HLS 模式一律直连 `http(s)://`，登录态改为把 `HTTPCookieStorage` 里对应域名的 Cookie 通过 `AVURLAssetHTTPCookiesKey` + `AVURLAssetHTTPHeaderFieldsKey`（`AVURLAssetHTTPHeaderFieldsKey`）交给 AVPlayer，播放列表与后续分段一起带 Cookie（公网 `jw_pub` 网关可过）
- **演员头像大量加载不出**：旧逻辑是「`av` 字段为空就直接画首字占位，有 `av` 就优先远程图（GitHub raw / jdbstatic）」——2097 位无 `av` 的演员即使 NAS 有本地头像也不去加载，有 `av` 的在公网也常被 GitHub 图源拖死/失败。新增 `ActorAvatarView`：**NAS 本地头像 `/wall-avatars/<idx>.webp` 优先 → 远程 `av` 兜底 → 都失败才显示首字渐变占位**（占位在下层，图加载成功即覆盖）；`ImageCache` 遇 404/403 不再重试等待；演员页与筛选面板统一使用
- **下拉刷新**：首页（同时刷新轮播与当前列表）、演员页、演员作品页、筛选结果页（详情点片商/导演/系列/演员/类别进入的页面）均加 `.refreshable { await store.load(force: true) … }`，刷新后重算列表
- **首页右上角按钮样式恢复**：上一版用 `sharedBackgroundVisibility(.hidden)` 关掉系统工具栏底反而变成不透明色块；现改回 **build 20 的原样写法**（`ToolbarItem(.topBarTrailing) { topRightBar }`，系统玻璃底 + 自绘 `ultraThinMaterial` 胶囊叠加、shadow 8/y3），即当初做出玻璃效果的那一版
- **「继续播放」板块不出现**：`WallStore.buildHaystack()` 只填了搜索文本，**从未填 `byCode` 索引**（`titleLower`、`actorIndexMap` 同样漏了），导致 `workByCode(rec.code)` 恒为 nil、继续播放列表永远为空；现三个索引一起补齐，标题改为「继续播放」
- **底栏改为整条自动隐藏**：去掉 iOS 26 的「收缩成一个按钮」（`.tabBarMinimizeBehavior(.never)`），首页下滑时通过 `.toolbar(chrome.hideTabBar ? .hidden : .visible, for: .tabBar)` **整条隐藏标签栏**，上滑/回顶恢复；切换标签页时重置隐藏状态（iOS 18–25 的自绘底栏仍走上滑淡出位移）
- 版本号 V0.0.9（build 23）


## V0.0.9 — 2026-12-30

### 修复（build 22 · 统一走 HLS 出画面 / 总时长 / 全屏返回竖屏与小窗重绘）
- **「进度在走但没画面」彻底换路**：实测两类直连链路在真机上都是只出声不出画——①设备端 MKV 解码（AVSampleBufferDisplayLayer，b17 起多次加固仍未出画）；②渐进式 MP4 走自定义资源代理（START-135 等 MP4 源，AVPlayer 只出音频）。唯一验证过能出画面的是 **NAS ffmpeg 转封装 fMP4 HLS**（ABP-984 实测有画）。现 `PlayerModel.loadPlay` 不再区分格式：**所有片源（mp4 / mkv / avi / wmv…）统一走 `startHLS` 会话**（`/api/wall/hls/KEY/SS/…`），设备端解码与 MP4 直连链路停用（代码保留未调用）
- **进度条总时长**：HLS event 列表起播阶段 AVPlayer 给不出总时长，新增 NAS 接口 `GET /api/wall/duration/:key`（容器内 ffprobe 读容器头，磁盘缓存 `data/wall/duration_cache.json`，首次 0.1–2.7s、命中 0.1s）；App `APIClient.probeDuration` 与起播并行请求，拿到后立即填 `knownDuration/duration`（实测 START-135 = 9676.9s、ABP-984 = 10117.9s）。续播/拖动重开会话时沿用该总时长
- **退出全屏仍横屏 / 布局错乱**：`PlayerOrientation.set` 改为「白名单 + 固定时间点多点重发（0/0.12/0.35/0.7/1.1/1.6/2.3/3.0s），新请求作废旧计划」，不再依赖可能不回调的失败回调；`DetailView.onChange(showFullPlayer=false)` 也立刻 `set(.portrait)`（与全屏页 `onDisappear` 双保险）
- **全屏返回后小窗黑屏**：转场结束 0.4s 后 `player.refreshAfterReturn()`——在已生成区间内重定位当前时间强制 AVPlayerLayer 重绘并确保处于播放态
- **小窗被底部标签栏压住**：详情页小窗播放期间 `.toolbar(.hidden, for: .tabBar)`，关闭小窗自动恢复
- 版本号 V0.0.9（build 22）


### 修复（build 21 · 主页右上角样式 / 进度条拖动 / 全屏自动横屏）
- **主页右上角按钮样式恢复上一版**：位置仍在导航栏右侧；问题是 iOS 26 会给导航栏工具栏项自动套一层系统 Liquid Glass 共享底，和自己画的胶囊叠成「胶囊套胶囊」走样。现对该工具栏项使用 `.sharedBackgroundVisibility(.hidden)`（iOS 26+，低版本分支保留原样）关掉系统底，恢复上一版自绘毛玻璃胶囊（`ultraThinMaterial` + 描边 + 阴影半径 10 / y 4）
- **视频进度条不能拖动（根因 + 修复）**：
  - 根因：MKV 设备端解码在当前机型上不出画面时，看门狗会自动回退 NAS HLS。该 HLS 是 ffmpeg 边转封装边生成的 `event` 播放列表：AVPlayer 拿不到总时长（进度条范围退化成 0~1 秒，拖了也无效），且向前跳转一旦超出已生成的几秒区间就无处可跳，进度会被弹回原位
  - NAS 端 `/api/wall/hls` 新增**带起点的会话**路由 `/api/wall/hls/:key/:ss/:file`：ffmpeg 以 `-ss ss` 输入定位（定位到附近关键帧、时间戳归零）从第 ss 秒开始转封装；带 `-ss` 的会话不再传 `-reconnect`（它会让 HTTP 输入变成不可字节定位、只能从头顺序丢弃）。实测 ABP-984 从 600s / 3600s 起播的会话，首个播放列表分别 1.7s / 3.2s 返回；播放列表内相对分段地址自动落在同一 `/KEY/SS/` 路径下；旧地址 `/api/wall/hls/:key/:file` 保持兼容
  - App 端改为**会话偏移**模型：`APIClient.hlsURL(code:source:ss:)` 生成带 ss 的会话地址；`PlayerModel` 用 `hlsBase` 记录会话起点，进度/总时长统一换算为内容时间；续播、设备端回退、拖动到已生成区间之外时，都以目标位置为起点重开 HLS 会话（不再依赖 AVPlayer 对 event 列表做精确 seek）；落在当前会话已生成区间内的快退 / 小幅快进仍用 AVPlayer 直接 seek；总时长沿用设备端解析出的 MKV 时长，不再丢失
  - 进度条改为自绘 `SeekBar`（DragGesture，30pt 热区、拖动时滑块放大、跟手实时更新），内嵌小窗与全屏共用，不再依赖系统 Slider
  - 设备端解码引擎加固：`MkvPlayerEngine.seek` 改为主线程同步切代数 + 立即归位时钟（`flush`，失败态补 `flushAndRemoveImage`），后台定位簇，跳转目标之前的帧用 `DoNotDisplay` 只解码不显示；`PlayerModel` 跳转后忽略旧位置时间戳（6 秒宽限），超时自动切 HLS 从目标位置继续；曾渲染失败的片源记入黑名单，之后直接走 HLS，不再每次白等看门狗
- **点全屏自动横屏**：新增 `PosterWallAppDelegate` 提供方向白名单（主界面固定竖屏）；`PlayerOrientation` 改为「更新白名单 → 整条控制器链 `setNeedsUpdateOfSupportedInterfaceOrientations` → `requestGeometryUpdate`」，转场动画期间被系统拒绝会自动重试；点全屏按钮那一刻就请求横屏（全屏页出现即接近横屏），退出全屏恢复竖屏
- 版本号 V0.0.9（build 21）


### 修复与重设计（build 19 · 播放器交互 / 无画面回退 / 主页顶栏）
- **有声音无画面**：设备端解码新增「无画面看门狗」——起播 1.5 秒后时间在走但视频帧计数为 0、或已入队但显示层未进入渲染状态（3 秒）时，自动携带当前进度回退到 NAS HLS；顶部副标题显示「本机解码」标识，便于确认当前走的是哪条链路
- **NAS HLS 兜底升级为 fMP4 分段**（`-hls_segment_type fmp4`，`EXT-X-MAP init.mp4`），iOS AVPlayer 对 HEVC/H.264 的 fMP4 HLS 兼容性远好于 MPEG-TS，避免回退后「有声音没画面」；实测 playlist 5s 出、`seg_00000.m4s` 200
- **播放器控制层重设计**（参考主流影视 App）：
  - 顶部：返回、标题/片源/解码模式、字幕菜单、片源切换、画中画
  - 底部：进度条与时间 + 第二行左侧手势提示、**右下角「倍速」按钮**（0.25x–3.0x，切换有 HUD）
  - 加载态：毛玻璃圆环大转圈 + 「正在加载片源… / 首次播放需连接 NAS」说明卡片，替代原来细小的胶囊提示
  - 点击响应：单击/双击改为自管 touches 事件判定（0.22s 窗口），不再等系统双击识别器超时，点一下立即出菜单；长按左/右半屏快退快进、横滑进度、左右竖滑亮度音量保留
- **主页右上角按钮**：账号 / 竖版横版 / 显示设置 / 筛选从悬浮层移入系统导航栏右侧，固定在最顶部，不再压住下方轮播图
- 版本号 V0.0.9（build 20）


### 变更（build 17 · 设备端解码 MKV，减轻 NAS 负担）
- **NAS 侧 HLS 限速**：实测全速转封装单个任务占 84% CPU 且把整部片的分段写进容器根分区。现改为 `-readrate 2` 节流、临时分段迁到 `/app/data/wall/hls_tmp`（挂在 100G 空闲的 /vol2）、并发上限 1、空闲 10 分钟回收；该链路只作设备端解码失败时的兜底
- **iOS 设备端 MKV 播放（新）**：
  - `MkvByteReader`：HTTP Range 随机读取 + 2MB 分块缓存，不下载整片、不占用 NAS 磁盘/CPU
  - `MkvParse`：EBML/Matroska 解析（SeekHead / Info / Tracks / Cues / Cluster / SimpleBlock / BlockGroup、lacing），支持 H.264 与 HEVC 视频轨、AAC 音频轨
  - `MkvCodec`：avcC / hvcC 参数集 → `CMVideoFormatDescription`，AAC AudioSpecificConfig → `CMAudioFormatDescription`
  - `MkvPlayerEngine`：视频走 `AVSampleBufferDisplayLayer`（VideoToolbox 硬件解码），音频走 `AVSampleBufferAudioRenderer`，由 `AVSampleBufferRenderSynchronizer` 统一时钟；按簇缓冲节流（最多领先 12 秒），Cues 定位跳转，无 Cues 时按簇扫描；播放/暂停/倍速/±10s/进度条/续播全部复用现有控制层
  - 选择策略：MKV 源优先设备端解码；遇到不支持的编码（如 AVI/WMV/MPG 或非 AAC 音频）或解码出错时**自动回退 NAS HLS**，不黑屏
- 版本号 V0.0.9（build 18）


### 新增与调整（build 16 · 继续观看 / 详情交互 / 字幕 / MKV）
- **继续观看**：主页轮播下按参考样式重做「继续观看」栏目（2 列横图卡片 + 标题 + 年份 + 进度条）；打开详情即记入最近观看，播放进度持续保存；标题与排版对齐参考截图
- **主页右上角**：原生工具栏按钮改为自绘毛玻璃胶囊按钮条（账号 / 竖版横版切换 / 显示设置 / 筛选），下滑与底栏一起自动隐藏、上滑恢复
- **详情页**：移除整行操作按钮；收藏 + 「+（加入片单）」移到导航栏右上角；复制按钮缩小放在番号旁；移除详情播放按钮（海报上已有）；关键信息中片商 / 导演 / 系列可点击跳转筛选结果页；题材、演员胶囊也可点击筛选（新增 `FilterResultsView`、`WallFilters` 增加 director/genre 条件）；预览截图改 2×2 网格，超过 4 张在第 4 张显示 +N，点击进入大图
- **详情推荐栏目**：截图下方新增「她主演的其他高评分影片」——从该演员评分最高的 24 部中按当前番号做稳定伪随机取 4 部（每次打开同一影片结果固定且不按机械排名），2×2 展示并可点击展开全部；再下方新增「所属系列」2×2 展示同系列其他影片并可展开
- **播放器**：去掉「适应/填充」与右上角退出按钮；全屏内嵌小窗新增右上角全屏按钮；长按改为 **左半屏连续快退 / 右半屏连续快进**（UIKit 手势层，带 HUD）；新增 **字幕自动加载与选择**（解析 play.json 字幕列表对应的 VTT，默认加载首条，顶部字幕菜单可切换/关闭，小窗与全屏同步显示）
- **MKV 播放**：NAS 新增 `/api/wall/hls/:key/:file`，ffmpeg 实时转封装 HLS（音频转 AAC、视频直接 copy，首段约 2 秒可用，并发上限 2、30 分钟回收）；App 对 MKV/AVI/WMV 等非 MP4 源自动走 HLS（如 ABP-984 实测可播）
- 版本号 V0.0.9（build 16）


### 修复（build 15 · 详情页内容整体右移/显示不全）
- 根因：`GeometryReader` 内使用 `ZStack` 包装背景与 `ScrollView`，背景子视图使 ZStack 宽度超出屏幕，`ZStack(alignment: .top)` 水平居中导致 ScrollView 整体向右偏移，只露出右侧一列
- 改为 `GeometryReader` 内仅放固定宽度的 `ScrollView`，背景图改挂 `.background` 不参与布局；内容宽度锁定为屏幕宽度
- 版本号 V0.0.9（build 15）


### 修复与增强（build 14 · 稳定性 / 布局 / 播放 / 隐私）
- **每次启动重新连接**：`loadCached()` 按 `IndexResponse/ActorsResponse` 包装对象解码，但缓存文件保存的是数组 → 永远命中失败。改为直接解码 `[Work]/[Actor]`，有缓存即秒进主页，网络探测/刷新全部后台执行
- **偶发「未找到可用的站点」**：入口探测改为**不跟随 302**（公网网关直接返回 302，不再多等一次登录页 HTML），局域网 1.6s、公网 5s 并自动重试；`resolve()` 改为局域网→公网顺序探测，指定入口失败回退并自愈回「自动」；后台刷新失败只显示顶部提示条，不再打断使用
- **主页轮播不显示**：新入库作品大量没有封面元数据（covers.json 无该番号），轮播改为仅选「最新入库且有封面」的作品中评分最高 10 部
- **下拉刷新后封面全白**：`CoverImage` 重新解析时不再清空已显示图片，新图成功才替换；图片请求失败自动重试一次
- **详情页内容超出屏幕**：顶层 `GeometryReader` 约束内容宽度为屏幕宽度，横向滚动区块不再撑宽整体；海报宽度铺满内容区（竖版 2:3 / 横版 1.484:1，完整显示不裁切）
- **详情页封面跟随主页模式**：主页为横版大图时详情也用横版，竖版时用竖版；背景使用同一张高清封面并加强毛玻璃（模糊 48 + 材质叠加）
- **截图灯箱**：支持双指捏合缩放（1x–5x）+ 放大后拖动 + 双击缩放；未放大时手指上滑超过 100pt 直接退出浏览（带位移/缩放/背景渐隐反馈）
- **播放慢/失败**：`StreamResourceLoader` 改为 `URLSessionDataDelegate` **流式转发**（响应头到达即回填总长度，数据边下边喂给 AVPlayer，不再整段缓冲），切换片源时正确释放旧会话；播放器加载中明确显示「正在加载片源…」，与失败原因区分
- **后台隐私保护**：`willResignActive` 时对内容整体高斯模糊并覆盖毛玻璃遮罩（类似银行 App 任务切换界面），回到前台恢复
- 版本号 V0.0.9（build 14）


### 变更（build 13 · 体验聚焦「看」）
- **主页轮播**：新增最新入库中评分最高的 10 部影片轮播（4.5s 自动切换、手动分页、TOP 序号、评分/清晰度/评分人数、毛玻璃标签与指示点）
- **继续播放**：新增本地播放记录（`PlaybackHistory`，持久化、最近 30 条），轮播下方展示「继续播放」横向卡片（封面、进度条、已看/总时长），点进详情自动从上次位置续播；支持长按移除，设置中可清空
- **影片详情重构**：高清竖版海报作为全屏背景并毛玻璃虚化；主视觉改为居中竖版海报 + 播放按钮（保留小窗播放与「上次看到」提示）；信息精简为「关键信息」卡片（番号/日期/时长/片商/导演/系列/大小），移除字幕、资源版本/ed2k、外链等管理下载类内容；题材/演员/简介/截图统一毛玻璃卡片，简介支持展开收起
- **界面毛玻璃化**：主页排序条、轮播标签、继续播放卡片、详情各区块与按钮统一 `.ultraThinMaterial` 玻璃质感
- **播放器增强**：快进/快退 ±10s 按钮、画面比例切换（适应/填充）、剩余时间切换、倍速扩充至 0.25x–3.0x、锁屏/控制中心 Now Playing 与远程控制（播放/暂停/±10s）、播放时屏幕常亮、播放进度记忆与续播、源切换保留进度记忆
- 版本号 V0.0.9（build 13）


### 修复（build 12 · 播放 / 演员作品 / 截图灯箱）
- **Cannot Open 无法播放**：`StreamResourceLoader` 对 206 响应误把分段 `Content-Length`（如 2 字节）当成文件总长写入 `contentInformationRequest.contentLength`，AVPlayer 判定资源异常直接报 Cannot Open。现改为从 `Content-Range` 解析总长度、按 dataRequest 区间请求、服务端忽略 Range 时本地切片、检测 HTML/401 响应给出明确错误；资源代理失败时自动回退直连地址重试一次。错误信息补上底层原因，且内嵌小窗出错时隐藏加载转圈与控件，显示「重试 / 关闭」
- **部分演员作品为空**：约 300 位演员（`c>0`）的索引未写入作品 `a` 数组，按索引筛选为 0；回退按标题中的演员名匹配
- **截图灯箱空白**：`fullScreenCover(isPresented:)` 与图片数组状态更新存在竞态，改用 `item` 载荷（`ViewerPayload`）原子弹出；空图时展示兜底提示
- 版本号 V0.0.9（build 12）


### 修复（build 11 · 连接 404）
- **入口地址被锁死**：旧版引导/快速路径会把「自定义地址/模式」强制写成首次选中的地址（可能是已失效的旧隧道），导致后续启动一直请求旧地址并报 404。现在改为只临时使用上次成功地址展示缓存，不改写用户选择的模式；单候选探测失败会自动回退到局域网/公网，并自愈恢复「自动」模式
- **公网口令网关兼容**：新增 `/api/access/login` 登录（jw_pub Cookie），登录时先过网关再登录海报墙账号；数据请求收到 401 或登录页 HTML 时自动重新过网关并重试一次
- 一次性迁移：历史被写成「自定义」的入口模式自动恢复为「自动（局域网优先）」
- 版本号 V0.0.9（build 11）


### 新增
- 启动快速路径：有上次成功通道与本地缓存时直接进入主页展示缓存，后台静默刷新；刷新失败在首页顶部显示错误提示条（重试 / 去设置切换通道）
- 详情页海报叠加播放按钮：点击在海报位置**内嵌小屏播放**（播放/暂停 + 进度 + 右下角全屏按钮），点全屏才进入全屏播放器
- 播放器显示**源名称**（来自 `/wall-data/play.json`：文件名 / 格式 / 字幕标记），源切换菜单带名称
- 播放通过 `AVAssetResourceLoader` 代理：由 URLSession 携带登录 Cookie 并透传 Range，解决登录态取流失败

### 修复
- **官方截图全部不显示**：fanart URL 需用归一化番号（`CAWD-992` → `CAWD992`），已按 web 端 norm 规则修正
- 截图区改为单行高度横向滑动，点击任一图片进入单图灯箱左右浏览
- **演员页 → 演员作品 → 点影片跳回演员作品页**：统一为 destination 式导航，修复路由错乱
- 移除详情页独立的「立即播放」按钮（播放入口统一到海报上）

### 新增（二轮增补）
- **播放手势**：双击播放/暂停、长按 2x 快进、左半屏上下滑调亮度、右半屏上下滑调音量、左右横滑拖动进度（带 HUD 提示）
- **画中画**：全屏播放器新增 PiP 按钮（`AVPictureInPictureController`），`Info.plist` 开启后台音频
- **自动横屏**：进入全屏自动转横屏、退出恢复竖屏（设置可关）
- **女优筛选**：筛选面板新增女优卡片（搜索 / 头像 / 作品数 / 评分 / 按作品数·评分·姓名排序 / 显示更多 / 取消选中），与 web 端演员筛选对齐；补齐「系列」筛选
- **演员墙**：排序（作品最多 / 评分最高 / 姓名）、评分与作品数展示、渐变占位头像、分页加载；演员作品页支持排序切片
- **实时帧率监控**：设置 → 播放 → 显示实时帧率，右上角悬浮 FPS 标签（≥55 绿 / ≥45 黄 / 其余红）
- **主页 UI**：顶部排序胶囊条（评分人数 / 评分 / 发行日期 / 最新入库 / 随机）+ 作品数、已选筛选 chips（可单个 × 或一键清空）、新卡片样式（底部渐变承载评分与标题）
- **设置 UI**：信息头卡（图标 / 版本 / 当前通道 / 账号）、外观模式图标选择、播放设置、图片磁盘缓存用量与一键清理

### 性能（主页滑动卡顿）
- 根因：① 每次 body 刷新都对 1.7 万条作品全量筛选+排序；② 卡片逐张 `onAppear` 线性查找与重复排序；③ 图片无磁盘缓存、原图全尺寸在主线程解码；④ 卡片阴影 + 每卡 `ultraThinMaterial` 实时模糊
- 修复：筛选结果异步防抖缓存（条件变化才重算一次）、下标访问替代线性查找、`ImageCache` 改为独立 400MB URLCache 磁盘缓存 + ImageIO 后台降采样（卡片 460/640px、详情 1100px）+ 同 URL 并发合并 + 滚动预取、卡片去除实时模糊与阴影改为渐变遮罩

### 变更
- 版本号 V0.0.9（build 10）

---

## V0.0.8 — 2026-12-30

### 新增
- 自定义全屏播放器：顶部返回 / 标题 / 源切换 / 倍速（0.5x–2x），中央播放暂停，底部可拖动进度条与时间，控制层自动隐藏，失败提示与重试
- 预览截图双 Tab：**影片截图**（`sh` 长图按 2 列规则裁成单帧）与 **官方截图**（`lf` 单图），网格内联展示
- 单图灯箱：左右分页滑动、双击 / 捏合缩放、页码计数

### 修复
- **无法播放**：服务端 `/api/wall/stream` 对 `application/octet-stream` 按扩展名修正为 `video/mp4`（NAS 补丁，integrity 34/34）；播放器注入 Cookie 头
- **Face ID 仍弹密码**：补充 `NSFaceIDUsageDescription`，解锁优先 `deviceOwnerAuthenticationWithBiometrics`；改用 `scenePhase == .background` 上锁，避免 Face ID 弹窗触发锁定循环
- **演员页点影片进不了详情**：`navigationDestination(for: Work.self)` 提升到 `ActorsView` 的 NavigationStack 根
- **账号面板显示两个登录框**：已登录时仅显示「当前账号 + 退出登录 / 切换账号」，点击切换才出现登录表单
- 卡片改为磨砂信息条（ultraThinMaterial）+ 圆角 12 + 描边阴影，页面加品牌渐变底

### 变更
- 版本号 V0.0.8（build 8）

---

## V0.0.7 — 2026-12-30

### 新增
- **iOS 26+ 原生 Liquid Glass 底栏**：使用系统 `TabView` + `Tab`，并在 iOS 26 上启用 `.tabBarMinimizeBehavior(.onScrollDown)` 原生下滑收起；iOS 18–25 回退到自绘玻璃底栏
- CI 切换到 `macos-26-intel`（macOS 26 / Xcode 26+，自带 iOS 26 SDK），并自动选择最新 Xcode

### 修复
- **版本号一直显示 1.0.0**：`Info.plist` 的 `CFBundleShortVersionString` / `CFBundleVersion` 改为 `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)`，跟随工程构建配置

### 变更
- 版本号 V0.0.7（build 7）

---

## V0.0.6 — 2026-12-30

### 新增
- 海报墙右上角**账号按钮**：未登录 / 已登录（粉色）状态，弹层内登录、切换账号、退出登录
- 海报墙右上角**显示设置**：封面样式（竖版海报 / 横版大图）、每行列数（自适应 / 3 / 4 / 5）、图片质量（质量优先 / 节省流量）
- 底部玻璃栏**下滑自动隐藏、上滑恢复**

### 重构
- 底栏改为自绘 Liquid Glass 风格悬浮胶囊：超薄毛玻璃 + 镜面高光 + 渐变描边 + 胶囊选中态；页面内容延伸至屏幕底部，玻璃后可见真实内容模糊
- **详情页按 Emby 风格重排**：顶部大图（竖/横切换）→ 标题/原标题/评分 → 操作行（播放/收藏/片单/复制/预告）→ 信息表 → 题材 → 简介全文 → 演员 → **内联预览截图**（横向滑动，点击查看大图）→ 资源版本 → 外链；文字自动换行不截断
- 账号登录/注销从「设置」移至海报墙右上角；设置保留外观、连接入口、Face ID、缓存、关于

### 变更
- 版本号 V0.0.6（build 6）

---

## V0.0.5 — 2026-12-30

### 新增
- 外观设置（设置 → 外观）：**跟随系统 / 浅色 / 深色 / 按时间自动切换（默认 20:00–06:00）/ 按屏幕亮度自动切换（默认低于 20%）**
- 「深色模式使用深灰配色」开关：深色模式下背景改用深灰而非纯黑
- 自绘 Liquid Glass 风格悬浮玻璃底栏：超薄材质 + 高光描边 + 胶囊选中态 + 弹性过渡，浅色/深色自适应

### 修复
- 公网播放：AVPlayer 通过 `AVURLAsset` 请求头注入口令网关 Cookie，修复登录态下无法取流
- 详情页播放检测改为尝试前 3 个播放源，并自动定位到可用源

### 变更
- 移除固定深色，界面跟随外观设置（默认跟随系统）
- 版本号 V0.0.5（build 5）

---

## V0.0.4 — 2026-12-30

### 新增
- 底部 Tab 导航：**海报墙 / 演员 / 收藏 / 设置**（`MainTabView`）
- 使用系统 `Tab` API（iOS 18+），在 iOS 26/27 上自动采用系统 **Liquid Glass 玻璃材质**底栏；旧系统回退毛玻璃
- 新增「演员」页：头像网格、作品数、搜索，点击进入该演员作品墙
- 新增「收藏」页：我的收藏网格、我的片单列表、新建片单、片单详情
- 设置页新增「关于」区块，显示当前版本号与更新日志摘要

### 变更
- 首页默认排序改为 **评分人数**（与网页版默认一致）
- 设置入口从海报墙右上角齿轮移至底部 Tab
- 部署目标提升至 **iOS 18.0**
- 版本号体系由 1.0.0 调整为 0.0.4（build 4）

---

## V0.0.3 — 2026-12-30

### 修复
- 修复外网首页「连接失败」：`?v=` 查询串被编码为 `%3F` 导致 `/wall-data/index.json` 404
- 探测逻辑将 401/302/403 视为服务在线（口令网关拦截 ≠ 不可达）

### 新增
- 启动自动网络引导：并发探测局域网 / 公网 / 上次成功 / 自定义入口，站点连通后才提示登录，登录成功才进入主页面
- 全新 App 图标（深色影院底 + 粉色双层海报卡片 + 播放三角 + 胶片孔）

### 变更
- App 名称改为「影视中心」

---

## V0.0.2 — 2026-12-30

### 新增
- 预置固定公网入口 `http://zhouzq.asia:8899`
- `Info.plist` 为 `zhouzq.asia` 添加 HTTP 例外（ATS 仅放行该域名）
- 设置页支持「从剪贴板粘贴当前公网链接」

---

## V0.0.1 — 2026-12-30

### 新增
- 首个可用版本：SwiftUI 海报墙客户端
- 海报网格 / 搜索 / 筛选 / 排序 / 详情 / 截图 / 播放 / 收藏 / 片单 / 设置
- GitHub Actions（`macos-15-intel`）自动编译并产出未签名 IPA
- 局域网 + 公网双入口，凭据存 Keychain
