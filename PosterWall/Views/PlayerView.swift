import SwiftUI
import AVKit
import UIKit
import UniformTypeIdentifiers

// MARK: - 资源代理：拦截播放请求，由 URLSession 携带登录 Cookie 并透传 Range

final class StreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let scheme = "pwstream"
    private var tasks: [ObjectIdentifier: URLSessionTask] = [:]
    private let lock = NSLock()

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

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let orig = originalURL(from: loadingRequest.request.url) else { return false }
        var req = URLRequest(url: orig)
        req.httpMethod = "GET"
        if let range = loadingRequest.request.value(forHTTPHeaderField: "Range") {
            req.setValue(range, forHTTPHeaderField: "Range")
        } else if let dr = loadingRequest.dataRequest {
            let start = dr.requestedOffset
            if dr.requestsAllDataToEndOfResource {
                req.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
            } else if dr.requestedLength > 0 {
                req.setValue("bytes=\(start)-\(start + Int64(dr.requestedLength) - 1)", forHTTPHeaderField: "Range")
            }
        }
        let key = ObjectIdentifier(loadingRequest)
        let task = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            self?.lock.lock()
            self?.tasks.removeValue(forKey: key)
            self?.lock.unlock()
            if let error = error {
                loadingRequest.finishLoading(with: error)
                return
            }
            guard let http = response as? HTTPURLResponse else {
                loadingRequest.finishLoading(with: NSError(domain: "PosterWall", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效响应"]))
                return
            }
            if let info = loadingRequest.contentInformationRequest {
                info.isByteRangeAccessSupported = true
                if http.expectedContentLength > 0 { info.contentLength = http.expectedContentLength }
                let mime = http.mimeType ?? "video/mp4"
                info.contentType = UTType(mimeType: mime)?.identifier ?? "public.mpeg-4"
            }
            if let d = data { loadingRequest.dataRequest?.respond(with: d) }
            loadingRequest.finishLoading()
        }
        lock.lock()
        tasks[key] = task
        lock.unlock()
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        lock.lock()
        let t = tasks.removeValue(forKey: key)
        lock.unlock()
        t?.cancel()
    }
}

// MARK: - 播放器内核

final class PlayerModel: ObservableObject {
    let player = AVPlayer()

    @Published var isPlaying = false
    @Published var isReady = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var errorText: String = ""
    @Published var rate: Float = 1.0

    private var loader: StreamResourceLoader?
    private var timeObserver: Any?
    private var statusObs: NSKeyValueObservation?
    private var timeObs: NSKeyValueObservation?
    private var endObs: NSObjectProtocol?

    init(url: URL? = nil) {
        if let u = url { load(u) }
    }

    deinit {
        if let t = timeObserver { player.removeTimeObserver(t) }
        statusObs?.invalidate()
        timeObs?.invalidate()
        if let e = endObs { NotificationCenter.default.removeObserver(e) }
    }

    func load(_ url: URL) {
        errorText = ""
        isReady = false
        currentTime = 0
        duration = 0
        cleanup()
        let loader = StreamResourceLoader()
        self.loader = loader
        let proxied = StreamResourceLoader.proxiedURL(url) ?? url
        let asset = AVURLAsset(url: proxied)
        asset.resourceLoader.setDelegate(loader, queue: .main)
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
                    if d.isFinite && d > 0 { self.duration = d }
                    self.player.playImmediately(atRate: self.rate)
                    self.isPlaying = true
                case .failed:
                    self.errorText = item.error?.localizedDescription ?? "无法播放该资源"
                default:
                    break
                }
            }
        }
        timeObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            DispatchQueue.main.async {
                self?.isPlaying = (p.timeControlStatus == .playing)
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] t in
            guard let self = self else { return }
            self.currentTime = t.seconds.isFinite ? t.seconds : 0
            if self.duration <= 0 {
                let d = self.player.currentItem?.duration.seconds ?? 0
                if d.isFinite && d > 0 { self.duration = d }
            }
        }
        endObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.isPlaying = false
            self?.player.seek(to: .zero)
            self?.currentTime = 0
        }
    }

    private func cleanup() {
        if let t = timeObserver { player.removeTimeObserver(t); timeObserver = nil }
        statusObs?.invalidate(); statusObs = nil
        timeObs?.invalidate(); timeObs = nil
        if let e = endObs { NotificationCenter.default.removeObserver(e); endObs = nil }
    }

    func togglePlay() {
        if isPlaying { player.pause() } else { player.playImmediately(atRate: rate) }
    }

    func pause() { player.pause() }

    func seek(to seconds: Double) {
        let t = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = max(0, seconds)
    }

    func setRate(_ r: Float) {
        rate = r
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

    func makeUIView(context: Context) -> PlayerContainerView {
        let v = PlayerContainerView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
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

// MARK: - 详情页内嵌小屏播放器

struct InlinePlayerView: View {
    @ObservedObject var model: PlayerModel
    let onToggleFullscreen: () -> Void
    let onClose: () -> Void

    @State private var dragging = false
    @State private var dragValue: Double = 0

    var body: some View {
        ZStack {
            Color.black
            VideoLayerView(player: model.player)
            if !model.errorText.isEmpty { errorOverlay }
            controls
        }
        .frame(height: 280)
        .clipped()
    }

    private var errorOverlay: some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("播放失败").font(.caption.weight(.semibold)).foregroundStyle(.white)
            Text(model.errorText)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 24)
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
            }
            .padding(10)
            Spacer()
            Button { model.togglePlay() } label: {
                ZStack {
                    Circle().fill(.ultraThinMaterial).frame(width: 54, height: 54)
                    if model.isReady {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            VStack(spacing: 2) {
                Slider(
                    value: Binding(
                        get: { dragging ? dragValue : model.currentTime },
                        set: { dragValue = $0 }
                    ),
                    in: 0...max(model.duration, 1),
                    onEditingChanged: { editing in
                        if editing {
                            dragging = true
                            dragValue = model.currentTime
                        } else {
                            dragging = false
                            model.seek(to: dragValue)
                        }
                    }
                )
                .tint(.pink)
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

// MARK: - 全屏播放界面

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

    private let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoLayerView(player: model.player)
                .ignoresSafeArea()
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }
            if showControls { controlsView }
            if !model.errorText.isEmpty { errorView }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear { scheduleHide() }
    }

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
                colors: [.black.opacity(0.65), .clear, .black.opacity(0.75)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .transition(.opacity)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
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
                Text(currentSourceLabel)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer()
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
            Menu {
                ForEach(rates, id: \.self) { r in
                    Button(rateLabel(r) + (r == model.rate ? " ✓" : "")) {
                        model.setRate(r)
                    }
                }
            } label: {
                Text(rateLabel(model.rate))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var sourcePosition: Int {
        sources.firstIndex(where: { $0.id == currentSource }) ?? 0
    }

    private var currentSourceLabel: String {
        if let s = sources.first(where: { $0.id == currentSource }) {
            return "\(s.displayName) · \(s.shortTags)"
        }
        return sources.isEmpty ? "播放中" : "源 \(currentSource + 1)"
    }

    private var centerButton: some View {
        Button {
            model.togglePlay()
            scheduleHide()
        } label: {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 72, height: 72)
                if model.isReady {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Text(fmtTime(dragging ? dragValue : model.currentTime))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 48, alignment: .leading)
            Slider(
                value: Binding(
                    get: { dragging ? dragValue : model.currentTime },
                    set: { dragValue = $0 }
                ),
                in: 0...max(model.duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        dragging = true
                        dragValue = model.currentTime
                    } else {
                        dragging = false
                        model.seek(to: dragValue)
                    }
                }
            )
            .tint(.pink)
            Text(fmtTime(model.duration))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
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
                    if let u = APIClient.shared.streamURL(urlCode, index: currentSource) { model.load(u) }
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

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.18)) {
            showControls.toggle()
        }
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        guard showControls else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
            if !dragging && showControls {
                withAnimation(.easeInOut(duration: 0.2)) { showControls = false }
            }
        }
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
