import SwiftUI
import AVKit
import UIKit

// MARK: - 播放器内核

final class PlayerModel: ObservableObject {
    let player = AVPlayer()

    @Published var isPlaying = false
    @Published var isReady = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var errorText: String = ""
    @Published var rate: Float = 1.0

    private var timeObserver: Any?
    private var statusObs: NSKeyValueObservation?
    private var timeObs: NSKeyValueObservation?
    private var endObs: NSObjectProtocol?

    init(url: URL) {
        load(url)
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
        let asset = Self.makeAsset(url)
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

    static func makeAsset(_ url: URL) -> AVURLAsset {
        var headers: [String: String] = [:]
        if let cookies = HTTPCookieStorage.shared.cookies(for: url) {
            let c = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            if !c.isEmpty { headers["Cookie"] = c }
        }
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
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

// MARK: - 全屏播放界面

struct PlayerScreen: View {
    let title: String
    let sourceIndices: [Int]
    let urlFor: (Int) -> URL?
    let onClose: () -> Void

    @StateObject private var model: PlayerModel
    @State private var currentSource: Int
    @State private var showControls = true
    @State private var dragging = false
    @State private var dragValue: Double = 0

    private let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    init(title: String, sourceIndices: [Int], urlFor: @escaping (Int) -> URL?, onClose: @escaping () -> Void) {
        self.title = title
        self.sourceIndices = sourceIndices
        self.urlFor = urlFor
        self.onClose = onClose
        let first = sourceIndices.first ?? 0
        _currentSource = State(initialValue: first)
        let u = urlFor(first) ?? URL(string: "about:blank")!
        _model = StateObject(wrappedValue: PlayerModel(url: u))
    }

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
        .onDisappear { model.pause() }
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
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer()
            if sourceIndices.count > 1 {
                Menu {
                    ForEach(sourceIndices, id: \.self) { idx in
                        Button("源 \(idx + 1)\(idx == currentSource ? " ✓" : "")") {
                            switchSource(idx)
                        }
                    }
                } label: {
                    Text("源 \(currentSource + 1)")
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
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Text(fmt(dragging ? dragValue : model.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 46, alignment: .leading)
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
                Text(fmt(model.duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 46, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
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
                    if let u = urlFor(currentSource) { model.load(u) }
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
        currentSource = idx
        if let u = urlFor(idx) { model.load(u) }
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
        if r == 1.0 { return "1.0x" }
        if r == floor(r) { return "\(Int(r)).0x" }
        return "\(r)x"
    }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite && s > 0 else { return "00:00" }
        let total = Int(s)
        let h = total / 3600
        let m = (total % 3600) / 60
        let sec = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%02d:%02d", m, sec)
    }
}
