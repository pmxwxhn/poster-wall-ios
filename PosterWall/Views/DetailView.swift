import SwiftUI
import UIKit

/// 影片详情：高清封面毛玻璃虚化背景 + 关键信息；海报点击内嵌小窗播放
struct DetailView: View {
    @EnvironmentObject var store: WallStore
    let work: Work

    @State private var showPlaylist = false
    @State private var showFullPlayer = false
    @State private var viewer: ViewerPayload?
    @State private var copied = false
    @State private var detailReady = false

    @StateObject private var player = PlayerModel()
    @StateObject private var inlineSubs = SubtitleStore()
    @State private var inlinePlaying = false
    @State private var currentSource = 0
    @ObservedObject private var history = PlaybackHistory.shared
    @ObservedObject private var prefs = WallPrefs.shared

    @State private var shots = ShotSet()
    @State private var shotsLoading = false
    @State private var shotTab = 0
    @State private var synopsisExpanded = false

    // 推荐区块
    @State private var actorRecs: [Work] = []
    @State private var actorRecsTotal = 0
    @State private var seriesRecs: [Work] = []
    @State private var seriesRecsTotal = 0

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

    private var primaryActorIndex: Int? {
        if let i = work.a.first { return i }
        if let n = cast.first { return store.actorIndex(named: n) }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    mediaBlock(width: max(0, w - 32))
                    titleBlock
                    keyInfoCard
                    genresBlock
                    synopsisBlock
                    castBlock
                    shotsBlock
                    actorRecsSection
                    seriesRecsSection
                }
                .frame(width: w, alignment: .leading)
                .padding(.top, 8)
                .padding(.bottom, 60)
            }
            .frame(width: w, height: geo.size.height)
            .background {
                backgroundPoster
            }
        }
        .navigationTitle(work.k)
        .navigationBarTitleDisplayMode(.inline)
        // 小窗播放时隐藏底部标签栏，避免压住小窗进度条等控件
        .toolbar(inlinePlaying ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { store.toggleFav(work.k) } label: {
                    Image(systemName: store.fav.contains(work.k) ? "heart.fill" : "heart")
                        .foregroundStyle(store.fav.contains(work.k) ? .pink : .primary)
                }
                Button { showPlaylist = true } label: {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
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
            if !open {
                persistProgress(force: true)
                // 退出全屏：立刻强制恢复竖屏（多点重发，覆盖收起转场动画期间系统忽略请求的情况）
                PlayerOrientation.set(.portrait)
                // 转场结束后让小窗图层重绘当前画面并保持在播
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if !showFullPlayer && inlinePlaying { player.refreshAfterReturn() }
                }
            }
        }
        .task(id: work.k) {
            PlaybackHistory.shared.touch(code: work.k, title: work.title)
            actorRecs = []
            seriesRecs = []
            actorRecsTotal = 0
            seriesRecsTotal = 0
            await store.loadDetail()
            detailReady = true
            computeRecommendations()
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

    // MARK: - 背景：高清封面 + 毛玻璃虚化

    private var backgroundPoster: some View {
        ZStack {
            Color(.systemBackground)
            CoverImage(urls: posterURLs, maxPixel: 900)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .blur(radius: 48)
                .scaleEffect(1.35)
                .overlay(Color.black.opacity(0.32))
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
            if showFullPlayer {
                // 全屏播放时让内嵌图层让位，关闭全屏后重新挂载解码图层（设备端解码图层只能挂在一个宿主上）
                Color.black
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(width: width)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.14), lineWidth: 0.8))
                    .padding(.horizontal, 16)
            } else {
                InlinePlayerView(
                    model: player,
                    subtitles: inlineSubs,
                    onToggleFullscreen: {
                        persistProgress(force: true)
                        // 点全屏立刻请求横屏（全屏页出现时已接近横屏，避免转场被系统拒绝）
                        if prefs.autoLandscape { PlayerOrientation.set(.landscape) }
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
            }
        } else {
            posterCard(width: width)
        }
    }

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

    // MARK: - 标题、番号与复制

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
            HStack(spacing: 6) {
                Text(work.k)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Button {
                    UIPasteboard.general.string = work.k
                    copied = true
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                Spacer()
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

    // MARK: - 关键信息（可点击筛选）

    private struct FactItem {
        let label: String
        let value: String
        let route: FilterRoute?
    }

    private var factItems: [FactItem] {
        var out: [FactItem] = []
        out.append(FactItem(label: "番号", value: work.k, route: nil))
        if !work.d.isEmpty { out.append(FactItem(label: "发行日期", value: work.d, route: nil)) }
        if let d = detail, !d.rt.isEmpty { out.append(FactItem(label: "时长", value: d.rt, route: nil)) }
        if !work.m.isEmpty { out.append(FactItem(label: "片商", value: work.m, route: FilterRoute(kind: .maker, value: work.m))) }
        if let d = detail, !d.dir.isEmpty { out.append(FactItem(label: "导演", value: d.dir, route: FilterRoute(kind: .director, value: d.dir))) }
        if let d = detail, !d.ser.isEmpty { out.append(FactItem(label: "系列", value: d.ser, route: FilterRoute(kind: .series, value: d.ser))) }
        if work.z > 0 { out.append(FactItem(label: "大小", value: String(format: "%.1f GB", work.z), route: nil)) }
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
                    if let route = item.route {
                        NavigationLink {
                            FilterResultsView(route: route)
                        } label: {
                            factCell(item, clickable: true)
                        }
                        .buttonStyle(.plain)
                    } else {
                        factCell(item, clickable: false)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
        .padding(.horizontal, 16)
    }

    private func factCell(_ item: FactItem, clickable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.label).font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 3) {
                Text(item.value)
                    .font(.subheadline.weight(clickable ? .semibold : .regular))
                    .foregroundStyle(clickable ? Color.pink : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if clickable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.pink.opacity(0.8))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: - 题材（可点击筛选）

    @ViewBuilder
    private var genresBlock: some View {
        if !tags.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("题材").font(.subheadline.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, t in
                            NavigationLink {
                                FilterResultsView(route: FilterRoute(kind: .genre, value: t))
                            } label: {
                                Text(t)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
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

    // MARK: - 演员（可点击筛选）

    @ViewBuilder
    private var castBlock: some View {
        if !cast.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("演员").font(.subheadline.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(cast.enumerated()), id: \.offset) { _, n in
                            NavigationLink {
                                FilterResultsView(route: FilterRoute(kind: .actor, value: n, actorIndex: store.actorIndex(named: n)))
                            } label: {
                                Text(n)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 预览截图（2×2，超出自动隐藏，点击看大图）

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
                let imgs = currentShotImages
                let show = Array(imgs.prefix(4))
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(Array(show.enumerated()), id: \.offset) { idx, img in
                        Button {
                            openViewer(idx)
                        } label: {
                            Color.clear
                                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                                .overlay(
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFill()
                                )
                                .overlay {
                                    if idx == 3 && imgs.count > 4 {
                                        ZStack {
                                            Color.black.opacity(0.55)
                                            Text("+\(imgs.count - 4)")
                                                .font(.headline.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .clipped()
                        }
                        .buttonStyle(.plain)
                    }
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

    // MARK: - 猜你喜欢：她主演的其他高评分影片（2×2）

    @ViewBuilder
    private var actorRecsSection: some View {
        if actorRecsTotal > 0 && !actorRecs.isEmpty {
            let actorName = cast.first ?? (primaryActorIndex.flatMap { store.actors[safe: $0]?.n } ?? "")
            let route = FilterRoute(kind: .actor, value: actorName, actorIndex: primaryActorIndex)
            VStack(alignment: .leading, spacing: 10) {
                Text("她主演的其他高评分影片")
                    .font(.subheadline.weight(.semibold))
                twoByTwoGrid(actorRecs)
                NavigationLink {
                    FilterResultsView(route: route)
                } label: {
                    HStack {
                        Text("她主演的其他高评分影片")
                        Text("（\(actorRecsTotal) 部）").foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.pink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 所属系列（2×2）

    @ViewBuilder
    private var seriesRecsSection: some View {
        if let ser = detail?.ser, !ser.isEmpty, seriesRecsTotal > 0, !seriesRecs.isEmpty {
            let route = FilterRoute(kind: .series, value: ser)
            VStack(alignment: .leading, spacing: 10) {
                Text("所属系列")
                    .font(.subheadline.weight(.semibold))
                twoByTwoGrid(seriesRecs)
                NavigationLink {
                    FilterResultsView(route: route)
                } label: {
                    HStack {
                        Text("所属系列")
                        Text("（\(seriesRecsTotal) 部）").foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.pink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
            .padding(.horizontal, 16)
        }
    }

    private func twoByTwoGrid(_ list: [Work]) -> some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 12
        ) {
            ForEach(Array(list.prefix(4).enumerated()), id: \.offset) { _, w in
                NavigationLink {
                    DetailView(work: w)
                } label: {
                    WorkCardView(work: w)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 推荐计算

    private func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        return h
    }

    private func computeRecommendations() {
        // 1) 当前演员的其他高评分影片：取评分最高的前 24 部，按当前影片番号做稳定伪随机排序后取 4 部
        let ai = primaryActorIndex
        let actorName = cast.first ?? (ai.flatMap { store.actors[safe: $0]?.n } ?? "")
        if ai != nil || !actorName.isEmpty {
            var f = WallFilters()
            if let ai = ai { f.actor = ai } else { f.query = actorName }
            f.sort = .score
            let matched = store.filtered(f).filter { $0.k != work.k && $0.s > 0 }
            actorRecsTotal = matched.count
            let pool = Array(matched.prefix(24))
            let seed = stableHash(work.k + "#" + actorName)
            let shuffled = pool.sorted { stableHash($0.k + "|\(seed)") < stableHash($1.k + "|\(seed)") }
            actorRecs = Array(shuffled.prefix(4))
        }
        // 2) 所属系列的其他影片
        if let ser = detail?.ser, !ser.isEmpty {
            var f = WallFilters()
            f.series = ser
            f.sort = .score
            let matched = store.filtered(f).filter { $0.k != work.k }
            seriesRecsTotal = matched.count
            seriesRecs = Array(matched.prefix(4))
        } else {
            seriesRecs = []
            seriesRecsTotal = 0
        }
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

    private func loadInlineSubtitle(_ source: PlaySource) {
        let track = source.subs.first
        Task { await inlineSubs.load(track) }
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
        guard let srcObj = sources.first(where: { $0.id == src }) else { return }
        currentSource = src
        let code = work.k
        let title = work.title
        player.onProgress = { t, d in
            PlaybackHistory.shared.update(code: code, title: title, progress: t, duration: d, source: src)
        }
        PlaybackHistory.shared.update(code: code, title: title, progress: start, duration: lastRecord?.duration ?? 0, source: src, force: true)
        loadInlineSubtitle(srcObj)
        player.loadPlay(code: code, source: srcObj, startAt: start)
        inlinePlaying = true
    }

    private func playSource(_ id: Int) {
        guard let srcObj = playList.first(where: { $0.id == id }) else { return }
        currentSource = id
        let code = work.k
        let title = work.title
        player.onProgress = { t, d in
            PlaybackHistory.shared.update(code: code, title: title, progress: t, duration: d, source: id)
        }
        PlaybackHistory.shared.update(code: code, title: title, progress: 0, duration: 0, source: id, force: true)
        loadInlineSubtitle(srcObj)
        player.loadPlay(code: code, source: srcObj, startAt: 0)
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
}

/// 灯箱数据载荷：用 item 方式弹出，避免 isPresented 与图片数组状态更新竞态导致空图
struct ViewerPayload: Identifiable {
    let id = UUID()
    let images: [UIImage]
    let title: String
    let startIndex: Int
}
