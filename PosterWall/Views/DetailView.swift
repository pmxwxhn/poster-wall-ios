import SwiftUI
import UIKit

/// 影片详情：竖版高清海报背景（毛玻璃虚化）+ 关键信息；播放入口在海报上，点击内嵌小窗播放
struct DetailView: View {
    @EnvironmentObject var store: WallStore
    let work: Work

    @State private var showPlaylist = false
    @State private var showFullPlayer = false
    @State private var showTrailer = false
    @State private var viewer: ViewerPayload?
    @State private var trailerURL: URL?
    @State private var copied = false
    @State private var detailReady = false

    @StateObject private var player = PlayerModel()
    @StateObject private var trailerModel = PlayerModel()
    @State private var inlinePlaying = false
    @State private var currentSource = 0
    @ObservedObject private var history = PlaybackHistory.shared
    @ObservedObject private var prefs = WallPrefs.shared

    @State private var shots = ShotSet()
    @State private var shotsLoading = false
    @State private var shotTab = 0
    @State private var synopsisExpanded = false

    private var detail: WorkDetail? { store.detail[work.k] }

    /// 跟随主页封面模式：主页横版大图 → 详情也为横版；竖版海报 → 竖版
    private var coverSide: CoverSide {
        prefs.coverMode == .landscape ? .landscape : .portrait
    }

    private var posterURLs: [URL] {
        APIClient.shared.coverCandidates(work, covers: store.covers, tier: .quality, side: coverSide)
    }

    private var tags: [String] {
        work.g.split(separator: "|").map(String.init).filter { !$0.isEmpty }
    }

    private var cast: [String] {
        var out: [String] = []
        for n in store.actorNames(work) where !n.isEmpty && !out.contains(n) { out.append(n) }
        if let d = detail {
            for n in d.a where !n.isEmpty && !out.contains(n) { out.append(n) }
        }
        return out
    }

    private var currentShotImages: [UIImage] {
        shotTab == 0 ? shots.movie : shots.official
    }

    private var lastRecord: PlaybackRecord? {
        history.record(for: work.k)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            ZStack(alignment: .top) {
                backgroundPoster
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        mediaBlock(width: max(0, w - 32))
                        titleBlock
                        actionRow
                        keyInfoCard
                        genresBlock
                        synopsisBlock
                        castBlock
                        shotsBlock
                    }
                    .frame(width: w, alignment: .leading)
                    .padding(.top, 8)
                    .padding(.bottom, 60)
                }
            }
        }
        .navigationTitle(work.k)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { store.toggleFav(work.k) } label: {
                    Image(systemName: store.fav.contains(work.k) ? "heart.fill" : "heart")
                        .foregroundStyle(store.fav.contains(work.k) ? .pink : .primary)
                }
            }
        }
        .sheet(isPresented: $showPlaylist) {
            PlaylistSheet(targetCode: work.k).environmentObject(store)
        }
        .fullScreenCover(item: $viewer) { payload in
            ShotViewer(images: payload.images, title: payload.title, startIndex: payload.startIndex)
        }
        .fullScreenCover(isPresented: $showFullPlayer) {
            PlayerScreen(
                model: player,
                title: work.title,
                sources: playList,
                currentSource: $currentSource,
                onSwitch: { idx in playSource(idx) },
                onClose: { showFullPlayer = false },
                urlCode: work.k
            )
        }
        .onChange(of: showFullPlayer) { _, open in
            if !open { persistProgress(force: true) }
        }
        .fullScreenCover(isPresented: $showTrailer) {
            PlayerScreen(
                model: trailerModel,
                title: "\(work.k) 预告",
                sources: [],
                currentSource: .constant(0),
                onSwitch: { _ in },
                onClose: { showTrailer = false; trailerModel.pause() }
            )
        }
        .task(id: work.k) {
            await store.loadDetail()
            detailReady = true
            await store.loadPlayMap()
            shotsLoading = true
            shots = await ShotLoader.load(detail: store.detail[work.k], code: work.k)
            shotsLoading = false
            if shots.movie.isEmpty && !shots.official.isEmpty { shotTab = 1 }
        }
        .onDisappear {
            persistProgress(force: true)
            player.pause()
        }
        .alert("已复制", isPresented: $copied) {
            Button("好", role: .cancel) {}
        }
    }

    // MARK: - 背景：高清竖版海报 + 毛玻璃虚化

    private var backgroundPoster: some View {
        ZStack {
            Color(.systemBackground)
            CoverImage(urls: posterURLs, maxPixel: 900)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .blur(radius: 48)
                .scaleEffect(1.35)
                .overlay(Color.black.opacity(0.32))
            // 叠加毛玻璃材质，让背景呈现明显磨砂质感
            Rectangle().fill(.ultraThinMaterial).opacity(0.62)
            LinearGradient(
                colors: [
                    Color(.systemBackground).opacity(0.06),
                    Color(.systemBackground).opacity(0.45),
                    Color(.systemBackground).opacity(0.90)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    // MARK: - 海报 / 内嵌播放

    @ViewBuilder
    private func mediaBlock(width: CGFloat) -> some View {
        if inlinePlaying {
            InlinePlayerView(
                model: player,
                onToggleFullscreen: {
                    persistProgress(force: true)
                    showFullPlayer = true
                },
                onClose: {
                    persistProgress(force: true)
                    inlinePlaying = false
                    player.pause()
                },
                onRetry: { playSource(currentSource) }
            )
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(width: width)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.14), lineWidth: 0.8))
            .padding(.horizontal, 16)
        } else {
            posterCard(width: width)
        }
    }

    /// 海报宽度铺满内容区（手机屏幕宽度 - 左右 16），高度按当前模式比例自适应；完整显示不裁切
    private func posterCard(width: CGFloat) -> some View {
        let pw = max(160, width)
        let ph: CGFloat = coverSide == .portrait ? pw * 1.5 : pw / 1.484
        return ZStack {
            CoverImage(urls: posterURLs, showProgress: true, fit: true, maxPixel: 1200)
                .frame(width: pw, height: ph)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                .frame(width: pw, height: ph)
            if !playList.isEmpty {
                Button { startInlinePlay() } label: {
                    ZStack {
                        Circle().fill(.ultraThinMaterial).frame(width: 68, height: 68)
                        Image(systemName: "play.fill")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                            .offset(x: 2)
                    }
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                }
                .buttonStyle(.plain)
            } else if !detailReady {
                ProgressView().tint(.white).padding(10).background(.ultraThinMaterial, in: Circle())
            }
            if let rec = lastRecord, rec.progress > 5, rec.fraction < 0.97 {
                VStack {
                    Spacer()
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 9, weight: .bold))
                        Text("上次看到 \(fmtTime(rec.progress))").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 12)
                }
            }
        }
        .frame(width: pw, height: ph)
        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
        .padding(.horizontal, 16)
    }

    // MARK: - 标题与评分

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(work.title)
                .font(.title3.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            if let d = detail, !d.o.isEmpty {
                Text(d.o)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                Text(String(format: "%.2f", work.s)).font(.subheadline.weight(.semibold))
                Text("\(work.n) 人评分").font(.caption).foregroundStyle(.secondary)
                if !work.r.isEmpty { badge(work.r, color: .pink) }
                if !work.st.isEmpty { badge(statusText, color: .secondary) }
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: - 操作按钮（玻璃圆形）

    private var actionRow: some View {
        HStack(spacing: 10) {
            iconAction(store.fav.contains(work.k) ? "heart.fill" : "heart",
                       color: store.fav.contains(work.k) ? .pink : .primary) {
                store.toggleFav(work.k)
            }
            iconAction("list.bullet", color: .primary) { showPlaylist = true }
            iconAction("doc.on.doc", color: .primary) {
                UIPasteboard.general.string = work.k
                copied = true
            }
            iconAction("play.rectangle", color: .primary) { openTrailer() }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    private func iconAction(_ name: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 42, height: 42)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 关键信息（玻璃卡片，仅展示观看所需信息）

    private var factItems: [(String, String)] {
        var out: [(String, String)] = []
        out.append(("番号", work.k))
        if !work.d.isEmpty { out.append(("发行日期", work.d)) }
        if let d = detail, !d.rt.isEmpty { out.append(("时长", d.rt)) }
        if !work.m.isEmpty { out.append(("片商", work.m)) }
        if let d = detail, !d.dir.isEmpty { out.append(("导演", d.dir)) }
        if let d = detail, !d.ser.isEmpty { out.append(("系列", d.ser)) }
        if work.z > 0 { out.append(("大小", String(format: "%.1f GB", work.z))) }
        return out
    }

    private var keyInfoCard: some View {
        let items = factItems
        return VStack(alignment: .leading, spacing: 10) {
            Text("关键信息").font(.subheadline.weight(.semibold))
            LazyVGrid(
                columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading,
                spacing: 12
            ) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.0).font(.caption2).foregroundStyle(.secondary)
                        Text(item.1)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
        .padding(.horizontal, 16)
    }

    // MARK: - 题材

    @ViewBuilder
    private var genresBlock: some View {
        if !tags.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("题材").font(.subheadline.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, t in
                            Text(t)
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 简介

    @ViewBuilder
    private var synopsisBlock: some View {
        if let d = detail, !d.p.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("简介").font(.subheadline.weight(.semibold))
                Text(d.p)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .lineLimit(synopsisExpanded ? nil : 5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if d.p.count > 120 {
                    Button(synopsisExpanded ? "收起" : "展开全部") {
                        withAnimation(.easeInOut(duration: 0.2)) { synopsisExpanded.toggle() }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.pink)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
            .padding(.horizontal, 16)
        } else if !detailReady {
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.7)
                Text("详情加载中…").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 演员

    @ViewBuilder
    private var castBlock: some View {
        if !cast.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("演员").font(.subheadline.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(cast.enumerated()), id: \.offset) { _, n in
                            Text(n)
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 预览截图（双 Tab + 单行横向滑动）

    private var shotsBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("预览截图").font(.subheadline.weight(.semibold))
                Spacer()
            }
            HStack(spacing: 8) {
                shotTabButton(0, title: "影片截图", count: shots.movie.count)
                shotTabButton(1, title: "官方截图", count: shots.official.count)
                Spacer()
            }
            if shotsLoading {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.7)
                    Text("截图加载中…").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            } else if currentShotImages.isEmpty {
                Text(shotTab == 0 ? "暂无影片截图" : "暂无官方预览截图")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(currentShotImages.enumerated()), id: \.offset) { idx, img in
                            Button {
                                openViewer(idx)
                            } label: {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 170, height: 100)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .clipped()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
        .padding(.horizontal, 16)
    }

    private func shotTabButton(_ idx: Int, title: String, count: Int) -> some View {
        Button {
            shotTab = idx
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.caption.weight(.medium))
                Text("\(count)").font(.caption2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(shotTab == idx ? Color.pink.opacity(0.22) : Color.clear, in: Capsule())
            .foregroundStyle(shotTab == idx ? Color.pink : Color.secondary)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func openViewer(_ idx: Int) {
        let imgs = currentShotImages
        guard !imgs.isEmpty else { return }
        viewer = ViewerPayload(
            images: imgs,
            title: "\(work.k) · \(shotTab == 0 ? "影片截图" : "官方截图")",
            startIndex: min(max(0, idx), imgs.count - 1)
        )
    }

    // MARK: - 播放逻辑

    private var statusText: String {
        switch work.st {
        case "ok": return "已入库"
        case "mid": return "离线中"
        default: return "未离线"
        }
    }

    private var playList: [PlaySource] {
        store.playSources[ShotLoader.normCode(work.k)] ?? []
    }

    private func startInlinePlay() {
        let sources = playList
        guard let first = sources.first else { return }
        var src = first.id
        var start = 0.0
        if let rec = lastRecord, sources.contains(where: { $0.id == rec.sourceIndex }) {
            src = rec.sourceIndex
            if rec.progress > 5 && (rec.duration <= 0 || rec.progress < rec.duration - 8) {
                start = rec.progress
            }
        }
        currentSource = src
        guard let u = APIClient.shared.streamURL(work.k, index: src) else { return }
        let code = work.k
        let title = work.title
        player.onProgress = { t, d in
            PlaybackHistory.shared.update(code: code, title: title, progress: t, duration: d, source: src)
        }
        PlaybackHistory.shared.update(code: code, title: title, progress: start, duration: lastRecord?.duration ?? 0, source: src, force: true)
        player.load(u, startAt: start)
        inlinePlaying = true
    }

    private func playSource(_ id: Int) {
        currentSource = id
        guard let u = APIClient.shared.streamURL(work.k, index: id) else { return }
        let code = work.k
        let title = work.title
        player.onProgress = { t, d in
            PlaybackHistory.shared.update(code: code, title: title, progress: t, duration: d, source: id)
        }
        PlaybackHistory.shared.update(code: code, title: title, progress: 0, duration: 0, source: id, force: true)
        player.load(u, startAt: 0)
    }

    private func persistProgress(force: Bool = false) {
        guard player.duration > 0 || player.currentTime > 0 else { return }
        PlaybackHistory.shared.update(
            code: work.k,
            title: work.title,
            progress: player.currentTime,
            duration: player.duration,
            source: currentSource,
            force: force
        )
    }

    private func openTrailer() {
        Task {
            if let r = try? await APIClient.shared.trailer(work.k),
               let s = r.src,
               let u = APIClient.shared.absolute(s) {
                trailerURL = u
                trailerModel.load(u)
                showTrailer = true
            }
        }
    }
}

/// 灯箱数据载荷：用 item 方式弹出，避免 isPresented 与图片数组状态更新竞态导致空图
struct ViewerPayload: Identifiable {
    let id = UUID()
    let images: [UIImage]
    let title: String
    let startIndex: Int
}
