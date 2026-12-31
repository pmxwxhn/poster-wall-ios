import SwiftUI
import AVKit
import UIKit
import UniformTypeIdentifiers
import MediaPlayer

// MARK: - 资源代理：拦截播放请求，由 URLSession 携带登录 Cookie 并透传 Range

final class StreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate {
    static let scheme = "pwstream"

    private struct Pending {
        let request: AVAssetResourceLoadingRequest
        let wantStart: Int64
        let wantLen: Int64
        var received: Int64 = 0
        var sent: Int64 = 0
        var status: Int = 0
    }

    private var pending: [Int: Pending] = [:]
    private var taskMap: [Int: URLSessionDataTask] = [:]
    private let lock = NSLock()
    private var session: URLSession!
    private var closed = false
    let delegateQueue = DispatchQueue(label: "pwstream.delegate", qos: .userInitiated)
    private let opQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return q
    }()

    override init() {
        super.init()
        opQueue.underlyingQueue = delegateQueue
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = .shared
        cfg.httpShouldSetCookies = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 30
        cfg.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: opQueue)
    }

    /// 切换片源/关闭播放器时释放会话并结束未完成请求
    func shutdown() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        let all = pending
        pending.removeAll()
        let tasks = taskMap
        taskMap.removeAll()
        lock.unlock()
        for (_, t) in tasks { t.cancel() }
        for (_, p) in all {
            p.request.finishLoading(with: NSError(domain: "PosterWall", code: -999, userInfo: [NSLocalizedDescriptionKey: "已取消"]))
        }
        session.invalidateAndCancel()
    }

    static func proxiedURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        var comps = URLComponents()
        comps.scheme = Self.scheme
        comps.host = scheme + "." + host
        comps.port = url.port
        comps.path = url.path
        comps.query = url.query
        return comps.url
    }

    private func originalURL(from url: URL?) -> URL? {
        guard let url = url, url.scheme == Self.scheme, let host = url.host else { return nil }
        let parts = host.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        var comps = URLComponents()
        comps.scheme = String(parts[0])
        comps.host = String(parts[1])
        comps.port = url.port
        comps.path = url.path
        comps.query = url.query
        return comps.url
    }

    /// 从 Content-Range 解析资源总长度：bytes 0-1/9329158415 → 9329158415
    private static func totalLength(from http: HTTPURLResponse, wantLen: Int64) -> Int64 {
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/") {
            let tail = cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            if let n = Int64(tail), n > 0 { return n }
        }
        if http.statusCode == 200 && http.expectedContentLength > 0 { return http.expectedContentLength }
        return http.expectedContentLength
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let orig = originalURL(from: loadingRequest.request.url) else { return false }
        lock.lock()
        if closed { lock.unlock(); return false }
        lock.unlock()

        var req = URLRequest(url: orig)
        req.httpMethod = "GET"
        req.timeoutInterval = 30
        var wantStart: Int64 = 0
        var wantLen: Int64 = -1
        if let dr = loadingRequest.dataRequest {
            wantStart = dr.requestedOffset
            if dr.requestsAllDataToEndOfResource {
                wantLen = -1
            } else if dr.requestedLength > 0 {
                wantLen = Int64(dr.requestedLength)
            }
        }
        if wantLen > 0 {
            req.setValue("bytes=\(wantStart)-\(wantStart + wantLen - 1)", forHTTPHeaderField: "Range")
        } else if wantStart > 0 {
            req.setValue("bytes=\(wantStart)-", forHTTPHeaderField: "Range")
        }

        let task = session.dataTask(with: req)
        let id = task.taskIdentifier
        lock.lock()
        pending[id] = Pending(request: loadingRequest, wantStart: wantStart, wantLen: wantLen)
        taskMap[id] = task
        lock.unlock()
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        lock.lock()
        var cancelId: Int?
        for (id, p) in pending where p.request === loadingRequest {
            cancelId = id
            break
        }
        var task: URLSessionDataTask?
        if let id = cancelId {
            pending.removeValue(forKey: id)
            task = taskMap.removeValue(forKey: id)
        }
        lock.unlock()
        task?.cancel()
    }

    // MARK: URLSessionDataDelegate（收到响应头即回填总长度，数据边到边转发，降低起播延迟）

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let id = dataTask.taskIdentifier
        lock.lock()
        guard var p = pending[id] else {
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        let mime = ((http?.mimeType) ?? "").lowercased()
        if code == 401 || !(200..<300).contains(code) || mime.contains("html") || mime.contains("json") {
            let msg = code == 401 ? "需要登录公网访问口令" : "服务器返回错误（HTTP \(code)）"
            pending.removeValue(forKey: id)
            taskMap.removeValue(forKey: id)
            lock.unlock()
            p.request.finishLoading(with: NSError(domain: "PosterWall", code: code == 401 ? 401 : -2, userInfo: [NSLocalizedDescriptionKey: msg]))
            completionHandler(.cancel)
            return
        }
        p.status = code
        pending[id] = p
        let isPlaylist = mime.contains("mpegurl") || (http?.url?.pathExtension.lowercased() == "m3u8")
        if !isPlaylist, let info = p.request.contentInformationRequest, let http = http {
            let total = Self.totalLength(from: http, wantLen: p.wantLen)
            info.isByteRangeAccessSupported = true
            if total > 0 { info.contentLength = total }
            let fixedMime = mime.isEmpty ? "video/mp4" : mime
            var ct = UTType(mimeType: fixedMime)?.identifier
            if ct == nil || fixedMime.contains("mp2t") { ct = "public.mpeg-2-transport-stream" }
            info.contentType = ct ?? "public.mpeg-4"
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        lock.lock()
        guard var p = pending[id] else {
            lock.unlock()
            return
        }
        let chunkStart = p.received
        let chunkEnd = chunkStart + Int64(data.count)
        p.received = chunkEnd

        var payload = data
        // 服务端忽略 Range 返回 200 时，跳过起始偏移之前的数据
        if p.status == 200 && p.wantStart > chunkStart {
            if p.wantStart >= chunkEnd {
                pending[id] = p
                lock.unlock()
                return
            }
            let cut = Int(p.wantStart - chunkStart)
            if cut < payload.count { payload = payload.subdata(in: cut..<payload.count) } else { payload = Data() }
        }
        if p.wantLen > 0 {
            let remain = p.wantLen - p.sent
            if remain <= 0 {
                pending[id] = p
                lock.unlock()
                return
            }
            if Int64(payload.count) > remain {
                payload = payload.prefix(Int(remain))
            }
        }
        p.sent += Int64(payload.count)
        let finished = p.wantLen > 0 && p.sent >= p.wantLen
        if finished {
            pending.removeValue(forKey: id)
            taskMap.removeValue(forKey: id)
        } else {
            pending[id] = p
        }
        let request = p.request
        lock.unlock()

        if !payload.isEmpty { request.dataRequest?.respond(with: payload) }
        if finished {
            request.finishLoading()
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        lock.lock()
        let p = pending.removeValue(forKey: id)
        taskMap.removeValue(forKey: id)
        lock.unlock()
        guard let p = p else { return }
        if let error = error {
            p.request.finishLoading(with: error)
        } else {
            p.request.finishLoading()
        }
    }
}

// MARK: - 系统亮度 / 音量

enum PlayerSystemUI {
    private static let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))

    static func currentBrightness() -> CGFloat { UIScreen.main.brightness }

    static func setBrightness(_ v: CGFloat) {
        UIScreen.main.brightness = min(1, max(0.01, v))
    }

    static func currentVolume() -> Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    static func setVolume(_ v: Float) {
        if volumeView.window == nil,
           let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
           let win = scene.windows.first {
            win.addSubview(volumeView)
        }
        if let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
            slider.value = min(1, max(0, v))
        }
    }
}

// MARK: - 播放器内核

final class PlayerModel: ObservableObject {
    let player = AVPlayer()
    /// 设备端 MKV 解码引擎（VideoToolbox 硬解，不经过 NAS 转封装）
    let mkv = MkvPlayerEngine()

    @Published var isPlaying = false
    @Published var isReady = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var errorText: String = ""
    @Published var rate: Float = 1.0
    @Published var isNative = false
    @Published var isBuffering = false
    /// 加载阶段提示文案（仅「首次播放」才提示连接 NAS 较慢，重载/续播/跳转各有对应文案）
    @Published var loadHint: String = ""
    /// 本次 App 运行期间已经发起过播放的片源（code_id），用于区分首次加载与再次加载
    private static var seenSourceKeys = Set<String>()

    /// 当前是否处于设备端解码模式；是则视图挂 MkvPlayerEngine 的 sample buffer 图层
    var nativeLayer: AVSampleBufferDisplayLayer? { isNative ? mkv.displayLayer : nil }

    /// 播放进度回调（t, duration），详情页用于写入「继续播放」记录
    var onProgress: ((Double, Double) -> Void)?
    private var pendingStart: Double = 0
    private var lastPlayRequest: (code: String, source: PlaySource)?
    private var nativeWatchdog: Timer?
    /// 当前是否 NAS HLS 分段会话（event playlist 按需生成）
    private var hlsMode = false
    /// 当前 HLS 会话起点（内容时间，秒）；0 表示从片头/直连
    private var hlsBase: Double = 0
    /// 已知总时长（原生解析或上次得到），重载 HLS 会话时保留
    private var knownDuration: Double = 0
    /// 设备端解码的跳转目标与宽限截止时间
    private var pendingNativeSeekTarget: Double?
    private var nativeSeekDeadline: Date = .distantPast
    /// 本机视频层渲染失败过的片源（code_id），后续直接走 HLS，避免每次都白等看门狗
    private static var nativeBlocklist = Set<String>()

    private var loader: StreamResourceLoader?
    private var timeObserver: Any?
    private var statusObs: NSKeyValueObservation?
    private var timeObs: NSKeyValueObservation?
    private var endObs: NSObjectProtocol?

    init(url: URL? = nil) {
        player.actionAtItemEnd = .pause
        if let u = url { load(u) }
    }

    deinit {
        if let t = timeObserver { player.removeTimeObserver(t) }
        statusObs?.invalidate()
        timeObs?.invalidate()
        if let e = endObs { NotificationCenter.default.removeObserver(e) }
        loader?.shutdown()
    }

    private var originalURL: URL?
    private var usingProxy = false
    private var proxyFallbackTried = false

    private func sourceKey(_ code: String, _ source: PlaySource) -> String { code + "_" + String(source.id) }

    // MARK: - 选路（统一走 NAS HLS-fMP4 会话：AVPlayer 实测可出画面，且支持会话起点跳转/续播）

    /// 所有片源（mp4 / mkv / avi / wmv…）统一走 NAS ffmpeg 转封装 HLS 会话：
    /// 设备端 MKV 解码在真机上只出声不出画（avsamplebuffer 图层问题未解决）、
    /// 渐进式 MP4 走自定义资源代理同样只出声不出画，故不再使用这两条链路。
    /// 会话带 ss 偏移：续播 / 拖动跳转都以目标位置重开会话，不依赖 AVPlayer 对 event 列表精确 seek。
    func loadPlay(code: String, source: PlaySource, startAt: Double = 0) {
        lastPlayRequest = (code, source)
        let start = max(0, startAt)
        knownDuration = 0
        hlsMode = false
        hlsBase = 0
        pendingNativeSeekTarget = nil
        let key = sourceKey(code, source)
        let first = !Self.seenSourceKeys.contains(key)
        Self.seenSourceKeys.insert(key)
        let hint: String
        if first {
            hint = "首次播放需连接 NAS，请稍候"
        } else if start > 5 {
            hint = "正在继续上次的播放进度…"
        } else {
            hint = "正在连接片源…"
        }
        startHLS(code: code, source: source, at: start, keepTotal: 0, hint: hint)
        // 并行向 NAS 要总时长（ffprobe 缓存，~0.1–2.5s），拿到后填进度条范围
        probeDuration(code: code, source: source)
    }

    private var durationProbeGen = 0

    private func probeDuration(code: String, source: PlaySource) {
        durationProbeGen += 1
        let gen = durationProbeGen
        let key = code + "_" + String(source.id)
        Task { [weak self] in
            guard let d = await APIClient.shared.probeDuration(code: code, source: source), d > 1 else { return }
            await MainActor.run {
                guard let self = self, self.durationProbeGen == gen else { return }
                // 换了片源后旧结果作废
                guard let req = self.lastPlayRequest, req.code + "_" + String(req.source.id) == key else { return }
                self.knownDuration = max(self.knownDuration, d)
                if self.duration <= 1 { self.duration = d }
            }
        }
    }

    func retry() {
        if let req = lastPlayRequest {
            // 失败重试从当前位置续播（此前是回到片头重来，暂停后续播遇到失败会被退回 00:00）
            let resumeAt = hlsMode ? max(0, currentTime - 1) : 0
            loadPlay(code: req.code, source: req.source, startAt: resumeAt)
            return
        }
        if let orig = originalURL {
            proxyFallbackTried = false
            startLoad(orig, proxy: true)
        }
    }

    private func startNative(raw: URL, code: String, source: PlaySource, startAt: Double) {
        errorText = ""
        isReady = false
        isPlaying = false
        currentTime = startAt
        duration = 0
        pendingStart = startAt
        cleanup()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        isNative = true
        isBuffering = true
        mkv.onReady = { [weak self] d in
            guard let self = self else { return }
            self.isReady = true
            self.isBuffering = false
            self.duration = d
            self.knownDuration = d
            self.errorText = ""
            self.currentTime = self.pendingStart
        }
        mkv.onTime = { [weak self] t in
            guard let self = self else { return }
            // 跳转后、新位置出帧前，忽略旧位置的时间戳，避免进度条被拉回去
            if let st = self.pendingNativeSeekTarget {
                if abs(t - st) < 2.5 || t > st {
                    self.pendingNativeSeekTarget = nil
                    self.nativeSeekDeadline = .distantPast
                } else if Date() < self.nativeSeekDeadline {
                    return
                } else {
                    self.pendingNativeSeekTarget = nil
                }
            }
            self.currentTime = t
            if let cb = self.onProgress { cb(t, self.duration) }
        }
        mkv.onPlaying = { [weak self] p in
            self?.isPlaying = p
        }
        mkv.onEnded = { [weak self] in
            guard let self = self else { return }
            self.isPlaying = false
            if self.duration > 0 { self.currentTime = self.duration }
        }
        mkv.onError = { [weak self] msg in
            guard let self = self else { return }
            // 设备端解码失败（如不支持的编码/无参数集）时自动回退 NAS HLS，并记住该片源下次直接走 HLS
            self.isBuffering = false
            if self.knownDuration <= 0, self.mkv.duration > 0 { self.knownDuration = self.mkv.duration }
            Self.nativeBlocklist.insert(self.sourceKey(code, source))
            self.switchToFallback(msg)
        }
        mkv.prepare(url: raw, startAt: startAt, autoplay: true, rate: rate)
        // 看门狗：①无画面（时间在走但没帧/显示层未渲染）→ 回退 HLS；②跳转后 6 秒位置没到目标 → 回退 HLS 从目标位置继续
        nativeWatchdog?.invalidate()
        nativeWatchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            guard self.isNative else { t.invalidate(); return }
            // 跳转宽限期：给新位置缓冲与重新起播的时间
            if Date() < self.nativeSeekDeadline { return }
            if let st = self.pendingNativeSeekTarget {
                self.pendingNativeSeekTarget = nil
                if abs(self.currentTime - st) > 4 {
                    t.invalidate()
                    Self.nativeBlocklist.insert(self.sourceKey(code, source))
                    self.switchToFallback("定位超时，已切换服务端转封装")
                }
                return
            }
            guard self.isReady, self.knownDuration > 0 else { return }
            let noFrames = self.mkv.framesEnqueued == 0 && self.currentTime > 1.5
            let notRendering = self.mkv.framesEnqueued > 0 && !self.mkv.isRendering && self.currentTime > 3.0
            if noFrames || notRendering {
                t.invalidate()
                Self.nativeBlocklist.insert(self.sourceKey(code, source))
                self.switchToFallback("设备端解码未输出画面，已切换服务端转封装")
            }
        }
    }

    /// 从设备端解码回退到 NAS HLS 会话，从当前（或指定）位置继续播
    private func switchToFallback(_ msg: String) {
        nativeWatchdog?.invalidate()
        nativeWatchdog = nil
        guard let req = lastPlayRequest else { errorText = msg; return }
        let at = currentTime > 1.5 ? currentTime : pendingStart
        let total = max(knownDuration, duration)
        isNative = false
        mkv.stop()
        startHLS(code: req.code, source: req.source, at: at, keepTotal: total)
    }

    /// 开启一个从 at 秒开始的 NAS HLS 会话（会话内时间 0 = 内容 at 附近）
    private func startHLS(code: String, source: PlaySource, at contentTime: Double, keepTotal: Double, hint: String = "正在连接片源…") {
        let target = max(0, contentTime)
        let ss = Int(target / 2.0) * 2
        guard let u = APIClient.shared.hlsURL(code: code, source: source, ss: ss) else {
            errorText = "无法获取播放地址"
            isBuffering = false
            return
        }
        hlsMode = true
        let base = Double(ss)
        var local = target - base
        if local < 0.35 { local = 0 }
        beginLoad(u, proxy: true, base: base, totalHint: max(keepTotal, knownDuration), localStart: local, hint: hint)
    }

    func load(_ url: URL, startAt: Double = 0) {
        originalURL = url
        proxyFallbackTried = false
        hlsMode = false
        hlsBase = 0
        beginLoad(url, proxy: true, base: 0, totalHint: 0, localStart: max(0, startAt))
    }

    private func startLoad(_ url: URL, proxy: Bool) {
        hlsMode = false
        beginLoad(url, proxy: proxy, base: 0, totalHint: max(duration, knownDuration), localStart: pendingStart)
    }

    private func beginLoad(_ url: URL, proxy: Bool, base: Double, totalHint: Double, localStart: Double, hint: String = "正在连接片源…") {
        errorText = ""
        isReady = false
        loadHint = hint
        currentTime = base + max(0, localStart)
        pendingStart = max(0, localStart)
        duration = max(0, totalHint)
        if totalHint > 0 { knownDuration = totalHint }
        cleanup()
        isBuffering = true
        isNative = false
        hlsBase = base
        usingProxy = proxy && !hlsMode
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let asset: AVURLAsset
        if hlsMode {
            // HLS 播放列表/分段不能走自定义 scheme 资源代理（AVFoundation 直接报 CoreMediaErrorDomain -12881），
            // 公网需要登录 Cookie → 通过 AVURLAsset 选项把 Cookie 交给 AVPlayer（播放列表与分段一起生效）
            self.loader = nil
            var opts: [String: Any] = [:]
            let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
            if !cookies.isEmpty {
                opts[AVURLAssetHTTPCookiesKey] = cookies
                let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                opts["AVURLAssetHTTPHeaderFieldsKey"] = ["Cookie": header]
            }
            asset = AVURLAsset(url: url, options: opts)
        } else if proxy, let proxied = StreamResourceLoader.proxiedURL(url) {
            let loader = StreamResourceLoader()
            self.loader = loader
            asset = AVURLAsset(url: proxied)
            asset.resourceLoader.setDelegate(loader, queue: loader.delegateQueue)
        } else {
            self.loader = nil
            asset = AVURLAsset(url: url)
        }
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)

        statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch item.status {
                case .readyToPlay:
                    self.isReady = true
                    self.errorText = ""
                    let d = item.duration.seconds
                    if d.isFinite && d > 1 { self.duration = max(self.duration, self.hlsBase + d) }
                    if self.pendingStart > 0.5 {
                        let t = CMTime(seconds: self.pendingStart, preferredTimescale: 600)
                        self.player.seek(to: t)
                        self.currentTime = self.hlsBase + self.pendingStart
                        self.pendingStart = 0
                    }
                    self.player.playImmediately(atRate: self.rate)
                    self.isPlaying = true
                case .failed:
                    // 代理模式失败时自动回退直连地址一次（局域网直连无需 Cookie）
                    if self.usingProxy, !self.proxyFallbackTried, let orig = self.originalURL {
                        self.proxyFallbackTried = true
                        let keep = max(self.duration, self.knownDuration)
                        let base = self.hlsBase
                        let local = max(0, self.currentTime - base)
                        self.beginLoad(orig, proxy: false, base: base, totalHint: keep, localStart: local, hint: "正在重新连接片源…")
                        return
                    }
                    let err = item.error as NSError?
                    var msg = item.error?.localizedDescription ?? "无法播放该资源"
                    if let e = err, let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError {
                        msg += "（\(underlying.localizedDescription)）"
                    }
                    self.errorText = msg
                default:
                    break
                }
            }
        }
        timeObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isPlaying = (p.timeControlStatus == .playing)
                self.isBuffering = (p.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] t in
            guard let self = self else { return }
            let sec = self.hlsBase + (t.seconds.isFinite ? t.seconds : 0)
            self.currentTime = sec
            if let it = self.player.currentItem {
                let d = it.duration.seconds
                if d.isFinite && d > 1 {
                    let tot = self.hlsBase + d
                    if tot > self.duration { self.duration = tot }
                }
            }
            if self.duration > 1 { self.knownDuration = max(self.knownDuration, self.duration) }
            if let cb = self.onProgress { cb(sec, self.duration) }
        }
        endObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.isPlaying = false
            self.player.seek(to: .zero)
            self.currentTime = self.duration > 1 ? self.duration : self.hlsBase
        }
    }

    private func cleanup() {
        if let t = timeObserver { player.removeTimeObserver(t); timeObserver = nil }
        statusObs?.invalidate(); statusObs = nil
        timeObs?.invalidate(); timeObs = nil
        if let e = endObs { NotificationCenter.default.removeObserver(e); endObs = nil }
        loader?.shutdown()
        loader = nil
        isNative = false
        isBuffering = false
        pendingNativeSeekTarget = nil
        nativeSeekDeadline = .distantPast
        nativeWatchdog?.invalidate()
        nativeWatchdog = nil
        mkv.stop()
    }

    func togglePlay() {
        if isNative {
            if isPlaying { mkv.pause() } else { mkv.play() }
            return
        }
        if isPlaying { player.pause() } else { player.playImmediately(atRate: rate) }
    }

    func play() {
        if isNative { mkv.play(); return }
        player.playImmediately(atRate: rate)
    }

    func pause() {
        if isNative { mkv.pause(); return }
        player.pause()
    }

    func skip(_ delta: Double) {
        seek(to: currentTime + delta)
    }

    func seek(to seconds: Double) {
        let target = duration > 1 ? min(max(0, seconds), duration) : max(0, seconds)
        if isNative {
            // 主线程同步：进度立即归位，忽略旧时间戳，给设备端引擎 6 秒宽限
            currentTime = target
            pendingNativeSeekTarget = target
            nativeSeekDeadline = Date().addingTimeInterval(6)
            mkv.seek(to: target)
            return
        }
        if hlsMode, let req = lastPlayRequest {
            let local = target - hlsBase
            // 落在当前会话已生成区间内 → AVPlayer 直接跳（快退 / 小幅快进）
            if local >= -0.3, let item = player.currentItem,
               let range = item.seekableTimeRanges.last?.timeRangeValue {
                let lo = range.start.seconds
                let hi = range.start.seconds + range.duration.seconds
                if local >= lo - 0.3 && local <= hi - 1.0 {
                    let lt = CMTime(seconds: max(0, local), preferredTimescale: 600)
                    player.seek(to: lt, toleranceBefore: .zero, toleranceAfter: .zero)
                    currentTime = target
                    return
                }
            }
            // 超出已生成区间（向前跳 / 跳出当前会话起点）→ 新开一个从目标位置开始的 HLS 会话
            startHLS(code: req.code, source: req.source, at: target, keepTotal: max(duration, knownDuration), hint: "正在定位到目标位置…")
            return
        }
        let t = CMTime(seconds: target, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
    }

    /// 从全屏返回小窗后调用：AVPlayerLayer 重新挂载后偶发不刷新画面，在已生成区间内重定位一次当前时间强制重绘并确保在播
    func refreshAfterReturn() {
        guard isReady, !isNative else { return }
        let local = currentTime - hlsBase
        if let item = player.currentItem, let r = item.seekableTimeRanges.last?.timeRangeValue {
            let lo = r.start.seconds
            let hi = lo + r.duration.seconds
            if local >= lo - 0.2 && local <= hi - 0.5 {
                player.seek(to: CMTime(seconds: max(0, local), preferredTimescale: 600),
                            toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        if isPlaying { player.playImmediately(atRate: rate) }
    }

    func setRate(_ r: Float) {
        rate = r
        if isNative { mkv.setRate(r); return }
        if isPlaying { player.playImmediately(atRate: r) }
    }
}

// MARK: - 视频渲染层

final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct VideoLayerView: UIViewRepresentable {
    let player: AVPlayer
    var gravity: AVLayerVideoGravity = .resizeAspect
    var onLayer: ((AVPlayerLayer) -> Void)? = nil

    func makeUIView(context: Context) -> PlayerContainerView {
        let v = PlayerContainerView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = gravity
        v.playerLayer.player = player
        onLayer?(v.playerLayer)
        return v
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
        if uiView.playerLayer.videoGravity != gravity { uiView.playerLayer.videoGravity = gravity }
        onLayer?(uiView.playerLayer)
    }
}

// MARK: - 设备端解码图层

final class NativeHostView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        for l in layer.sublayers ?? [] where l is AVSampleBufferDisplayLayer {
            l.frame = bounds
        }
    }
}

struct NativeVideoSurface: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> NativeHostView {
        let v = NativeHostView()
        v.backgroundColor = .black
        layer.videoGravity = .resizeAspect
        layer.frame = v.bounds
        v.layer.addSublayer(layer)
        return v
    }

    func updateUIView(_ uiView: NativeHostView, context: Context) {
        if layer.superlayer !== uiView.layer {
            uiView.layer.addSublayer(layer)
        }
        layer.frame = uiView.bounds
    }
}

struct PlayerVideoSurface: View {
    @ObservedObject var model: PlayerModel
    var gravity: AVLayerVideoGravity = .resizeAspect
    var onLayer: ((AVPlayerLayer) -> Void)? = nil

    var body: some View {
        if let layer = model.nativeLayer {
            NativeVideoSurface(layer: layer)
        } else {
            VideoLayerView(player: model.player, gravity: gravity, onLayer: onLayer)
        }
    }
}

// MARK: - 横竖屏控制

enum PlayerOrientation {
    private static var token = 0

    /// 更新 App 支持的方向白名单（AppDelegate 查询）
    static func allow(_ mask: UIInterfaceOrientationMask) {
        PosterWallAppDelegate.orientationMask = mask
    }

    /// 强制旋转：更新白名单，并在多个时间点重复请求（全屏弹出/收起转场期间系统会忽略请求，
    /// 只靠失败回调重试不可靠，所以固定间隔多点重发；新请求会让旧请求的计划全部作废）
    static func set(_ mask: UIInterfaceOrientationMask) {
        token += 1
        let myToken = token
        allow(mask)
        let schedule: [Double] = [0, 0.12, 0.35, 0.7, 1.1, 1.6, 2.3, 3.0]
        for (i, delay) in schedule.enumerated() {
            let work = {
                guard token == myToken else { return }
                request(mask)
            }
            if i == 0 {
                if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }

    private static func request(_ mask: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        var vc: UIViewController? = scene.keyWindow?.rootViewController ?? scene.windows.first?.rootViewController
        while let cur = vc {
            cur.setNeedsUpdateOfSupportedInterfaceOrientations()
            vc = cur.presentedViewController
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

// MARK: - 源显示名

extension PlaySource {
    var displayName: String {
        name.isEmpty ? "源 \(id + 1)" : name
    }
    var shortTags: String {
        var parts: [String] = []
        if !ext.isEmpty { parts.append(ext.uppercased()) }
        if hasSub { parts.append("字幕") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 自绘进度条（拖动手感可控、热区大，不依赖系统 Slider）

struct SeekBar: View {
    let value: Double
    let duration: Double
    let onScrubStart: () -> Void
    let onScrub: (Double) -> Void
    let onScrubEnd: (Double) -> Void

    @State private var scrubbing = false

    private let trackH: CGFloat = 4
    private let thumb: CGFloat = 13
    private let activeThumb: CGFloat = 19

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let dur = max(duration, 0.001)
            let shown = min(max(value, 0), dur)
            let frac = CGFloat(shown / dur)
            let th = scrubbing ? activeThumb : thumb
            let fillW = max(trackH, w * frac)
            let thumbX = min(max(w * frac - th / 2, 0), w - th)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.24))
                    .frame(width: w, height: trackH)
                Capsule()
                    .fill(Color.pink)
                    .frame(width: fillW, height: trackH)
                Circle()
                    .fill(.white)
                    .frame(width: th, height: th)
                    .shadow(color: .black.opacity(scrubbing ? 0.45 : 0.25), radius: scrubbing ? 5 : 2, y: 1)
                    .offset(x: thumbX)
            }
            .frame(width: w, height: 30, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let x = min(max(g.location.x, 0), w)
                        let t = Double(x / w) * dur
                        if !scrubbing {
                            scrubbing = true
                            onScrubStart()
                        }
                        onScrub(t)
                    }
                    .onEnded { g in
                        let x = min(max(g.location.x, 0), w)
                        let t = Double(x / w) * dur
                        scrubbing = false
                        onScrubEnd(t)
                    }
            )
        }
        .frame(height: 30)
    }
}

// MARK: - 详情页内嵌小屏播放器

struct InlinePlayerView: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var subtitles: SubtitleStore
    let onToggleFullscreen: () -> Void
    let onClose: () -> Void
    var onRetry: (() -> Void)? = nil

    @State private var dragging = false
    @State private var dragValue: Double = 0

    var body: some View {
        ZStack {
            Color.black
            PlayerVideoSurface(model: model)
            if model.errorText.isEmpty {
                if let cue = subtitles.cue(at: model.currentTime), !cue.isEmpty {
                    VStack {
                        Spacer()
                        Text(cue)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 5))
                            .padding(.horizontal, 20)
                            .padding(.bottom, 54)
                    }
                    .allowsHitTesting(false)
                }
                controls
            } else {
                errorOverlay
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { v in
                    if v.translation.height < -44 && abs(v.translation.width) < abs(v.translation.height) {
                        onToggleFullscreen()
                    }
                }
        )
    }

    private var errorOverlay: some View {
        ZStack {
            Color.black.opacity(0.72)
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("播放失败").font(.caption.weight(.semibold)).foregroundStyle(.white)
                Text(model.errorText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 24)
                HStack(spacing: 10) {
                    if let retry = onRetry {
                        Button("重试") { model.errorText = ""; retry() }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(.pink, in: Capsule())
                    }
                    Button("关闭") { onClose() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(.white.opacity(0.18), in: Capsule())
                }
            }
        }
    }

    private var controls: some View {
        VStack {
            HStack {
                Button { onClose() } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.ultraThinMaterial, in: Circle())
                }
                Spacer()
                if model.isReady {
                    Text(model.isPlaying ? "播放中" : "已暂停")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Button { onToggleFullscreen() } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            Spacer()
            if model.isReady && model.isBuffering {
                // 暂停续播 / 拖动后等待数据：显示「缓冲中」，不再套用首次加载的提示
                VStack(spacing: 8) {
                    ZStack {
                        Circle().fill(.ultraThinMaterial).frame(width: 54, height: 54)
                        ProgressView().tint(.white)
                    }
                    Text("缓冲中…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .allowsHitTesting(false)
            } else if model.isReady {
                Button { model.togglePlay() } label: {
                    ZStack {
                        Circle().fill(.ultraThinMaterial).frame(width: 54, height: 54)
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
            } else {
                VStack(spacing: 8) {
                    ZStack {
                        Circle().fill(.ultraThinMaterial).frame(width: 58, height: 58)
                        ProgressView().tint(.white)
                    }
                    Text("正在加载片源…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            Spacer()
            VStack(spacing: 2) {
                SeekBar(
                    value: dragging ? dragValue : model.currentTime,
                    duration: max(model.duration, 1),
                    onScrubStart: {
                        dragging = true
                        dragValue = model.currentTime
                    },
                    onScrub: { t in dragValue = t },
                    onScrubEnd: { t in
                        dragValue = t
                        dragging = false
                        model.seek(to: t)
                    }
                )
                HStack {
                    Text(fmtTime(dragging ? dragValue : model.currentTime))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white)
                    Text("/").font(.caption2).foregroundStyle(.white.opacity(0.5))
                    Text(fmtTime(model.duration))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Button { onToggleFullscreen() } label: {
                        Label("全屏", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }
}

// MARK: - 全屏播放界面（手势：双击播放/暂停、长按 2x、左滑亮度、右滑音量、横滑进度）

struct PlayerScreen: View {
    @ObservedObject var model: PlayerModel
    let title: String
    let sources: [PlaySource]
    @Binding var currentSource: Int
    let onSwitch: (Int) -> Void
    let onClose: () -> Void
    var urlCode: String = ""

    @State private var showControls = true
    @State private var dragging = false
    @State private var dragValue: Double = 0
    @State private var hideTask: Task<Void, Never>?

    // 手势状态
    private enum DragMode { case none, seek, brightness, volume }
    @State private var dragMode: DragMode = .none
    @State private var gestureStartTime: Double = 0
    @State private var gestureStartBrightness: CGFloat = 0
    @State private var gestureStartVolume: Float = 0
    @State private var seekPreview: Double = 0
    @State private var hudText: String = ""
    @State private var hudIcon: String = ""
    @State private var hudTask: Task<Void, Never>?
    @State private var panStartX: CGFloat = 0
    @State private var longSeekTask: Task<Void, Never>?
    @State private var lastNowPlayingUpdate: Double = -10

    // 字幕
    @StateObject private var subs = SubtitleStore()
    @State private var selectedSub: SubtitleTrack?

    // 画中画
    @State private var pipController: AVPictureInPictureController?
    // 剩余时间 / 锁屏控制
    @State private var showRemaining = false
    @State private var remoteTokens: [Any] = []

    private let rates: [Float] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerVideoSurface(model: model, onLayer: { layer in
                DispatchQueue.main.async {
                    if pipController == nil, AVPictureInPictureController.isPictureInPictureSupported() {
                        let src = AVPictureInPictureController.ContentSource(playerLayer: layer)
                        let c = AVPictureInPictureController(contentSource: src)
                        c.canStartPictureInPictureAutomaticallyFromInline = true
                        pipController = c
                    }
                }
            })
            .ignoresSafeArea()

            // 缓冲中（起播后卡顿等待数据时，如暂停续播/拖动后）：控制层收起时显示小转圈 +「缓冲中」，
            // 控制层展开时由中央状态提示接管，避免两层叠加
            if model.isBuffering && model.isReady && model.errorText.isEmpty && !showControls {
                VStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                    Text("缓冲中…")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
                .allowsHitTesting(false)
            }

            PlayerGestureOverlay(
                onSingleTap: { toggleControls() },
                onDoubleTap: { nx in handleDoubleTap(nx) },
                onLongPressBegan: { isRight in startLongSeek(forward: isRight) },
                onLongPressEnded: { stopLongSeek() },
                onPanBegan: { x in panStartX = x; stopLongSeek() },
                onPanChanged: { trans, size in handlePanChanged(trans, size) },
                onPanEnded: { trans, size in handlePanEnded(trans, size) }
            )

            if let cue = subs.cue(at: model.currentTime), !cue.isEmpty, model.errorText.isEmpty {
                VStack {
                    Spacer()
                    Text(cue)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.horizontal, 28)
                        .padding(.bottom, showControls ? 96 : 44)
                }
                .allowsHitTesting(false)
            }

            if showControls && model.errorText.isEmpty { controlsView }
            if !model.errorText.isEmpty { errorView }
            if !hudText.isEmpty { hudView }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if WallPrefs.shared.autoLandscape { PlayerOrientation.set(.landscape) }
            setupRemoteCommands()
            updateNowPlaying()
            scheduleHide()
        }
        .task(id: currentSource) {
            let list = tracks
            if let first = list.first {
                selectedSub = first
                await subs.load(first)
            } else {
                selectedSub = nil
                await subs.load(nil)
            }
        }
        .onDisappear {
            hideTask?.cancel()
            hudTask?.cancel()
            longSeekTask?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            teardownRemoteCommands()
            // 退出全屏一律恢复竖屏（主界面只支持竖屏）
            PlayerOrientation.set(.portrait)
        }
        .onChange(of: model.currentTime) { _, t in
            if abs(t - lastNowPlayingUpdate) >= 1.0 {
                lastNowPlayingUpdate = t
                updateNowPlaying()
            }
        }
        .onChange(of: model.isPlaying) { _, _ in updateNowPlaying() }
    }

    // MARK: 手势处理（UIKit 手势层回调：点击/双击/长按左右/拖动）

    private func handlePanChanged(_ translation: CGSize, _ size: CGSize) {
        let w = max(size.width, 1)
        if dragMode == .none {
            if abs(translation.width) > abs(translation.height) {
                dragMode = .seek
                gestureStartTime = model.currentTime
            } else if panStartX < w / 2 {
                dragMode = .brightness
                gestureStartBrightness = PlayerSystemUI.currentBrightness()
            } else {
                dragMode = .volume
                gestureStartVolume = PlayerSystemUI.currentVolume()
            }
        }
        switch dragMode {
        case .seek:
            let delta = Double(translation.width / w) * max(min(model.duration, 600), 120)
            let target = min(max(0, gestureStartTime + delta), model.duration)
            seekPreview = target
            let sign = delta >= 0 ? "+" : "-"
            let diff = Int(abs(target - gestureStartTime))
            flashHUD("\(fmtTime(target))  (\(sign)\(diff)s)", icon: delta >= 0 ? "forward.end.fill" : "backward.end.fill")
        case .brightness:
            let delta = -Float(translation.height / 320)
            let val = min(1, max(0.02, Float(gestureStartBrightness) + delta))
            PlayerSystemUI.setBrightness(CGFloat(val))
            flashHUD("亮度 \(Int(val * 100))%", icon: "sun.max.fill")
        case .volume:
            let delta = -Float(translation.height / 320)
            let val = min(1, max(0, gestureStartVolume + delta))
            PlayerSystemUI.setVolume(val)
            flashHUD("音量 \(Int(val * 100))%", icon: "speaker.wave.2.fill")
        case .none:
            break
        }
    }

    private func handlePanEnded(_ translation: CGSize, _ size: CGSize) {
        if dragMode == .seek { model.seek(to: seekPreview) }
        dragMode = .none
        scheduleHUDClear()
    }

    private func startLongSeek(forward: Bool) {
        longSeekTask?.cancel()
        hudTask?.cancel()
        hudIcon = forward ? "forward.fill" : "backward.fill"
        hudText = forward ? "快进中…" : "快退中…"
        longSeekTask = Task { @MainActor in
            while !Task.isCancelled {
                model.skip(forward ? 1.2 : -1.2)
                hudText = (forward ? "快进中 " : "快退中 ") + fmtTime(model.currentTime)
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    private func stopLongSeek() {
        guard longSeekTask != nil else { return }
        longSeekTask?.cancel()
        longSeekTask = nil
        scheduleHUDClear(delay: 0.35)
    }

    private func flashHUD(_ text: String, icon: String, autoHide: Bool = false) {
        hudTask?.cancel()
        hudText = text
        hudIcon = icon
        if autoHide { scheduleHUDClear(delay: 0.7) }
    }

    private func scheduleHUDClear(delay: Double = 0.9) {
        hudTask?.cancel()
        hudTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if !Task.isCancelled { hudText = "" }
        }
    }

    private var hudView: some View {
        VStack(spacing: 8) {
            Image(systemName: hudIcon).font(.title2.weight(.semibold))
            Text(hudText).font(.subheadline.weight(.semibold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    // MARK: 控制层

    private var controlsView: some View {
        VStack(spacing: 0) {
            topBar
            Spacer()
            centerButton
            Spacer()
            bottomBar
        }
        .background(
            LinearGradient(
                colors: [.black.opacity(0.68), .clear, .black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .transition(.opacity)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { onClose() } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(currentSourceLabel + (model.isNative ? " · 本机解码" : ""))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            Spacer()
            Menu {
                Button("关闭字幕" + (selectedSub == nil ? " ✓" : "")) {
                    selectedSub = nil
                    Task { await subs.load(nil) }
                }
                ForEach(tracks) { t in
                    Button(t.label + (selectedSub?.id == t.id ? " ✓" : "")) {
                        selectedSub = t
                        Task { await subs.load(t) }
                    }
                }
                if tracks.isEmpty {
                    Text("该片源暂无字幕")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "captions.bubble")
                    Text(selectedSub?.label ?? "字幕")
                        .lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
            }
            if pipController != nil {
                Button {
                    if let c = pipController {
                        if c.isPictureInPictureActive { c.stopPictureInPicture() } else { c.startPictureInPicture() }
                    }
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
            }
            if sources.count > 1 {
                Menu {
                    ForEach(Array(sources.enumerated()), id: \.offset) { idx, src in
                        Button("源 \(idx + 1) · \(src.displayName)（\(src.shortTags)）\(src.id == currentSource ? " ✓" : "")") {
                            switchSource(src.id)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "switch.2")
                        Text("源 \(sourcePosition + 1)")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private var sourcePosition: Int {
        sources.firstIndex(where: { $0.id == currentSource }) ?? 0
    }

    private var durationLabel: String {
        if showRemaining {
            let cur = dragging ? dragValue : model.currentTime
            return "-" + fmtTime(max(0, model.duration - cur))
        }
        return fmtTime(model.duration)
    }

    private var tracks: [SubtitleTrack] {
        sources.first(where: { $0.id == currentSource })?.subs ?? []
    }

    private var currentSourceLabel: String {
        if let s = sources.first(where: { $0.id == currentSource }) {
            return "源 \(sourcePosition + 1) · \(s.displayName) · \(s.shortTags)"
        }
        return sources.isEmpty ? "播放中" : "源 \(currentSource + 1)"
    }

    @ViewBuilder
    private var centerButton: some View {
        if model.isReady {
            if model.isBuffering {
                // 已就绪但等待数据（暂停续播、拖动后重新缓冲）：只提示「缓冲中」，不再出现首次加载文案
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                    Text("缓冲中…")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 22).padding(.vertical, 14)
                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 18))
                .allowsHitTesting(false)
            } else if !model.isPlaying {
                Button {
                    model.togglePlay()
                    scheduleHide()
                } label: {
                    ZStack {
                        Circle()
                            .fill(.ultraThinMaterial)
                            .frame(width: 76, height: 76)
                            .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
                        Image(systemName: "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: 2)
                    }
                }
                .buttonStyle(.plain)
            }
        } else {
            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(.ultraThinMaterial).frame(width: 76, height: 76)
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
                Text("正在加载片源…")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text(model.loadHint.isEmpty ? "请稍候" : model.loadHint)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            // 进度条行：当前时间 / 进度条 / 总时长（点击切换剩余时间）
            HStack(spacing: 10) {
                Text(fmtTime(dragging ? dragValue : (dragMode == .seek ? seekPreview : model.currentTime)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 50, alignment: .leading)
                SeekBar(
                    value: dragging ? dragValue : (dragMode == .seek ? seekPreview : model.currentTime),
                    duration: max(model.duration, 1),
                    onScrubStart: {
                        dragging = true
                        dragValue = model.currentTime
                        hideTask?.cancel()
                    },
                    onScrub: { t in dragValue = t },
                    onScrubEnd: { t in
                        dragValue = t
                        dragging = false
                        model.seek(to: t)
                        scheduleHide()
                    }
                )
                Button {
                    showRemaining.toggle()
                } label: {
                    Text(durationLabel)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 54, alignment: .trailing)
                }
                .buttonStyle(.plain)
            }
            // 操作行：播放 / 快退 / 快进 …… 倍速（最右）
            HStack(spacing: 16) {
                Button {
                    model.togglePlay()
                    scheduleHide()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 36)
                }
                .buttonStyle(.plain)

                Button {
                    model.skip(-10)
                    flashHUD("-10s", icon: "gobackward.10", autoHide: true)
                    scheduleHide()
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 36)
                }
                .buttonStyle(.plain)

                Button {
                    model.skip(10)
                    flashHUD("+10s", icon: "goforward.10", autoHide: true)
                    scheduleHide()
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 36)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Menu {
                    ForEach(rates, id: \.self) { r in
                        Button(rateLabel(r) + (r == model.rate ? " ✓" : "")) {
                            model.setRate(r)
                            flashHUD(rateLabel(r), icon: "speedometer", autoHide: true)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "speedometer")
                            .font(.system(size: 11, weight: .semibold))
                        Text(rateLabel(model.rate))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.8))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.14), lineWidth: 0.8))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var errorView: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.orange)
            Text("播放失败").font(.headline).foregroundStyle(.white)
            Text(model.errorText)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            HStack(spacing: 12) {
                Button("重试") {
                    model.retry()
                }
                .buttonStyle(.borderedProminent).tint(.pink)
                Button("关闭") { onClose() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 30)
    }

    private func switchSource(_ idx: Int) {
        onSwitch(idx)
        scheduleHide()
    }

    /// 双击左/右区域快退/快进 10 秒，中间播放暂停
    private func handleDoubleTap(_ nx: CGFloat) {
        if nx < 0.35 {
            model.skip(-10)
            flashHUD("-10s", icon: "gobackward.10", autoHide: true)
        } else if nx > 0.65 {
            model.skip(10)
            flashHUD("+10s", icon: "goforward.10", autoHide: true)
        } else {
            model.togglePlay()
            flashHUD(model.isPlaying ? "播放" : "暂停", icon: model.isPlaying ? "play.fill" : "pause.fill", autoHide: true)
        }
        scheduleHide()
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.18)) {
            showControls.toggle()
        }
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard showControls else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled && !dragging && dragMode == .none {
                withAnimation(.easeInOut(duration: 0.2)) { showControls = false }
            }
        }
    }

    // MARK: - 锁屏 / 控制中心（Now Playing + 远程控制）

    private func updateNowPlaying() {
        guard model.duration > 0 || model.isReady else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: currentSourceLabel,
            MPMediaItemPropertyPlaybackDuration: model.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: model.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: model.isPlaying ? Double(model.rate) : 0.0
        ]
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.isEnabled = true
        cc.pauseCommand.isEnabled = true
        cc.togglePlayPauseCommand.isEnabled = true
        cc.skipForwardCommand.isEnabled = true
        cc.skipForwardCommand.preferredIntervals = [10]
        cc.skipBackwardCommand.isEnabled = true
        cc.skipBackwardCommand.preferredIntervals = [10]
        remoteTokens.append(cc.playCommand.addTarget { _ in
            DispatchQueue.main.async { model.play() }
            return .success
        })
        remoteTokens.append(cc.pauseCommand.addTarget { _ in
            DispatchQueue.main.async { model.pause() }
            return .success
        })
        remoteTokens.append(cc.togglePlayPauseCommand.addTarget { _ in
            DispatchQueue.main.async { model.togglePlay() }
            return .success
        })
        remoteTokens.append(cc.skipForwardCommand.addTarget { _ in
            DispatchQueue.main.async { model.skip(10) }
            return .success
        })
        remoteTokens.append(cc.skipBackwardCommand.addTarget { _ in
            DispatchQueue.main.async { model.skip(-10) }
            return .success
        })
    }

    private func teardownRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        for t in remoteTokens {
            cc.playCommand.removeTarget(t)
            cc.pauseCommand.removeTarget(t)
            cc.togglePlayPauseCommand.removeTarget(t)
            cc.skipForwardCommand.removeTarget(t)
            cc.skipBackwardCommand.removeTarget(t)
        }
        remoteTokens.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func rateLabel(_ r: Float) -> String {
        if r == floor(r) { return String(format: "%.1fx", r) }
        return "\(r)x"
    }
}

func fmtTime(_ s: Double) -> String {
    guard s.isFinite && s > 0 else { return "00:00" }
    let total = Int(s)
    let h = total / 3600
    let m = (total % 3600) / 60
    let sec = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
    return String(format: "%02d:%02d", m, sec)
}


// MARK: - UIKit 手势层（点击 / 双击 / 长按左半或右半 / 拖动）

struct PlayerGestureOverlay: UIViewRepresentable {
    let onSingleTap: () -> Void
    let onDoubleTap: (CGFloat) -> Void
    let onLongPressBegan: (Bool) -> Void
    let onLongPressEnded: () -> Void
    let onPanBegan: (CGFloat) -> Void
    let onPanChanged: (CGSize, CGSize) -> Void
    let onPanEnded: (CGSize, CGSize) -> Void

    func makeUIView(context: Context) -> PlayerGestureUIView {
        let v = PlayerGestureUIView()
        assign(v)
        return v
    }

    func updateUIView(_ uiView: PlayerGestureUIView, context: Context) {
        assign(uiView)
    }

    private func assign(_ v: PlayerGestureUIView) {
        v.onSingleTap = onSingleTap
        v.onDoubleTap = onDoubleTap
        v.onLongPressBegan = onLongPressBegan
        v.onLongPressEnded = onLongPressEnded
        v.onPanBegan = onPanBegan
        v.onPanChanged = onPanChanged
        v.onPanEnded = onPanEnded
    }
}

final class PlayerGestureUIView: UIView, UIGestureRecognizerDelegate {
    var onSingleTap: (() -> Void)?
    var onDoubleTap: ((CGFloat) -> Void)?
    var onLongPressBegan: ((Bool) -> Void)?
    var onLongPressEnded: (() -> Void)?
    var onPanBegan: ((CGFloat) -> Void)?
    var onPanChanged: ((CGSize, CGSize) -> Void)?
    var onPanEnded: ((CGSize, CGSize) -> Void)?

    private var touchStart: CGPoint = .zero
    private var touchStartTime: TimeInterval = 0
    private var touchMoved = false
    private var lastTapTime: TimeInterval = 0
    private var singleTimer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    deinit {
        singleTimer?.invalidate()
    }

    private func commonInit() {
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        // 只保留长按与拖动识别器；单击/双击用 touches 事件自行判定，避免系统双击判定拖慢点击响应
        let long = UILongPressGestureRecognizer(target: self, action: #selector(handleLong(_:)))
        long.minimumPressDuration = 0.32
        long.allowableMovement = 30
        long.delegate = self
        long.cancelsTouchesInView = false

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.cancelsTouchesInView = false

        addGestureRecognizer(long)
        addGestureRecognizer(pan)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard let t = touches.first else { return }
        touchStart = t.location(in: self)
        touchStartTime = t.timestamp
        touchMoved = false
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        if hypot(p.x - touchStart.x, p.y - touchStart.y) > 14 { touchMoved = true }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard !touchMoved, let t = touches.first else { return }
        let now = t.timestamp
        guard now - touchStartTime < 0.4 else { return }
        if now - lastTapTime < 0.26 {
            lastTapTime = 0
            singleTimer?.invalidate()
            singleTimer = nil
            let nx = bounds.width > 0 ? t.location(in: self).x / bounds.width : 0.5
            onDoubleTap?(nx)
            return
        }
        lastTapTime = now
        singleTimer?.invalidate()
        singleTimer = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: false) { [weak self] _ in
            self?.singleTimer = nil
            self?.onSingleTap?()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        touchMoved = true
    }

    @objc private func handleLong(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            let x = g.location(in: self).x
            onLongPressBegan?(x > bounds.width / 2)
        case .ended, .cancelled, .failed:
            onLongPressEnded?()
        default:
            break
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let trans = g.translation(in: self)
        let size = bounds.size
        switch g.state {
        case .began:
            onPanBegan?(g.location(in: self).x)
        case .changed:
            onPanChanged?(CGSize(width: trans.x, height: trans.y), size)
        case .ended, .cancelled, .failed:
            onPanEnded?(CGSize(width: trans.x, height: trans.y), size)
        default:
            break
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let hasPan = (g is UIPanGestureRecognizer) || (other is UIPanGestureRecognizer)
        let hasLong = (g is UILongPressGestureRecognizer) || (other is UILongPressGestureRecognizer)
        return hasPan && hasLong
    }
}
