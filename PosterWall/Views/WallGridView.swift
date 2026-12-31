import SwiftUI
import UIKit
import Combine

struct WallGridView: View {
    @EnvironmentObject var store: WallStore
    @EnvironmentObject var chrome: ChromeState
    @ObservedObject private var prefs = WallPrefs.shared
    @State private var filters = WallFilters()
    /// 已计算好的筛选/排序结果，只在条件变化时重算一次（避免每次 body 刷新都对 1.7 万条数据排序）
    @State private var list: [Work] = []
    @State private var shown = 36
    @State private var showFilters = false
    @State private var showLayout = false
    @State private var showAccount = false
    @State private var navPath = NavigationPath()
    @State private var recomputeTask: Task<Void, Never>?
    @State private var carousel: [Work] = []
    @State private var carouselIndex = 0
    @ObservedObject private var history = PlaybackHistory.shared
    private let carouselTimer = Timer.publish(every: 4.5, on: .main, in: .common).autoconnect()

    private let sortChips: [SortMode] = [.votes, .score, .date, .new]

    var body: some View {
        NavigationStack(path: $navPath) {
            mainContent
                .navigationTitle("海报墙")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $filters.query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "番号 / 演员 / 片商 / 标题")
                // 右上角玻璃按钮放回系统导航栏（= build 20 的原样写法：系统玻璃底 + 自绘胶囊叠加才有通透玻璃感，
                // 之前用 sharedBackgroundVisibility(.hidden) 关掉系统底反而变成不透明色块）
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { topRightBar }
                }
                // 下滑隐藏整个底部标签栏（不用 iOS 26 的「收缩成一个按钮」）
                .toolbar(chrome.hideTabBar ? Visibility.hidden : Visibility.visible, for: .tabBar)
                .navigationDestination(for: Work.self) { w in
                    DetailView(work: w)
                }
                .sheet(isPresented: $showFilters) { FilterSheet(filters: $filters).environmentObject(store) }
                .sheet(isPresented: $showLayout) { LayoutSheet() }
                .sheet(isPresented: $showAccount) { AccountSheet().environmentObject(store) }
                .refreshable {
                    await store.load(force: true)
                    carousel = store.carouselWorks
                    recompute(immediate: true)
                }
                .task {
                    await store.load()
                    carousel = store.carouselWorks
                    recompute(immediate: true)
                }
                .onAppear {
                    if carousel.isEmpty && !store.works.isEmpty { carousel = store.carouselWorks }
                    if list.isEmpty && !store.works.isEmpty { recompute(immediate: true) }
                }
                .onReceive(carouselTimer) { _ in
                    guard carousel.count > 1 else { return }
                    withAnimation(.easeInOut(duration: 0.45)) {
                        carouselIndex = (carouselIndex + 1) % carousel.count
                    }
                }
                .onChange(of: filters) { _, _ in recompute() }
                .onChange(of: prefs.coverMode) { _, _ in shown = 36 }
                .onChange(of: prefs.columns) { _, _ in shown = 36 }
                .onChange(of: store.works.count) { _, _ in
                    carousel = store.carouselWorks
                    recompute(immediate: true)
                }
                .onChange(of: store.fav.count) { _, _ in
                    if filters.onlyFav { recompute(immediate: true) }
                }
        }
    }

    // MARK: - 列表计算（异步防抖，不阻塞滑动/输入）

    private func recompute(immediate: Bool = false) {
        recomputeTask?.cancel()
        let f = filters
        recomputeTask = Task { @MainActor in
            if !immediate {
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
            guard !Task.isCancelled else { return }
            let out = store.filtered(f)
            guard !Task.isCancelled else { return }
            list = out
            shown = 36
            prefetch(from: 0, count: 48)
        }
    }

    private func prefetch(from start: Int, count: Int) {
        guard !list.isEmpty else { return }
        let end = min(list.count, start + count)
        guard end > start else { return }
        let side: CoverSide = prefs.coverMode == .landscape ? .landscape : .portrait
        var urls: [URL] = []
        urls.reserveCapacity(end - start)
        let api = APIClient.shared
        for i in start..<end {
            if let u = api.coverCandidates(list[i], covers: store.covers, tier: prefs.tier, side: side).first {
                urls.append(u)
            }
        }
        ImageCache.shared.prefetch(urls, maxPixel: prefs.coverMode == .landscape ? 640 : 460)
    }

    // MARK: - 主体

    private var mainContent: some View {
        Group {
            if store.isLoading && store.works.isEmpty {
                loadingView
            } else if let err = store.errorMessage, store.works.isEmpty {
                errorView(err)
            } else {
                wallGrid
            }
        }
        .background(pageBackground)
    }

    private var pageBackground: some View {
        LinearGradient(
            colors: [Color.pink.opacity(0.10), Color.purple.opacity(0.07), Color.clear],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text(store.loadingText).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func errorView(_ err: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 44)).foregroundStyle(.orange)
            Text("连接失败").font(.headline)
            Text(err).font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
            Button("重试") { Task { await store.load(force: true) } }
                .buttonStyle(.borderedProminent).tint(.pink)
        }
    }

    private var wallGrid: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let err = store.errorMessage, !store.works.isEmpty {
                    errorBanner(err)
                }
                if !carousel.isEmpty {
                    carouselView
                }
                continueSection
                sortBar
                if filters.hasActiveFilters || !filters.query.isEmpty {
                    activeChips
                }
                LazyVGrid(columns: prefs.gridColumns, spacing: 12) {
                    ForEach(Array(list.prefix(shown).enumerated()), id: \.offset) { idx, w in
                        card(w)
                            .onAppear { onCardAppear(idx) }
                    }
                }
                .padding(.horizontal, 12)
                if shown < list.count {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.8)
                        Text("加载中 \(shown)/\(list.count)").font(.caption).foregroundStyle(.secondary)
                        Button("加载更多") { loadMore() }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.pink)
                    }
                    .padding(.vertical, 12)
                }
                if list.isEmpty && !store.works.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                        Text("没有符合条件的作品").font(.subheadline).foregroundStyle(.secondary)
                        Button("清空筛选") { resetFilters() }
                            .font(.caption.weight(.semibold)).foregroundStyle(.pink)
                    }
                    .padding(.top, 60)
                }
            }
            .padding(.bottom, 28)
        }
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            geo.contentOffset.y
        } action: { oldValue, newValue in
            handleScroll(oldValue, newValue)
        }
        .contentMargins(.bottom, 100, for: .scrollContent)
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: - 排序条与已选筛选 chips

    private var sortBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sortChips) { s in
                    let active = filters.sort == s
                    Button {
                        filters.sort = s
                    } label: {
                        Text(s.label)
                            .font(.caption.weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background {
                                Capsule().fill(active ? Color.pink : Color(.tertiarySystemFill))
                            }
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    filters.sort = .rand
                    recompute()
                } label: {
                    Label("随机", systemImage: "shuffle")
                        .font(.caption)
                        .foregroundStyle(filters.sort == .rand ? .pink : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(.ultraThinMaterial))
                }
                .buttonStyle(.plain)
                Spacer(minLength: 4)
                Text("共 \(list.count) 部")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
        .padding(.horizontal, 12)
    }

    // MARK: - 顶部轮播：最新入库 · 评分最高 10 部

    private var carouselView: some View {
        TabView(selection: $carouselIndex) {
            ForEach(Array(carousel.enumerated()), id: \.offset) { idx, w in
                carouselCard(idx, w)
                    .tag(idx)
                    .padding(.horizontal, 12)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: 200)
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 4) {
                ForEach(0..<carousel.count, id: \.self) { i in
                    Capsule()
                        .fill(i == carouselIndex ? Color.white : Color.white.opacity(0.35))
                        .frame(width: i == carouselIndex ? 14 : 5, height: 5)
                        .animation(.easeInOut(duration: 0.25), value: carouselIndex)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.trailing, 24)
            .padding(.bottom, 12)
        }
    }

    private func carouselCard(_ idx: Int, _ w: Work) -> some View {
        let urls = APIClient.shared.coverCandidates(w, covers: store.covers, tier: prefs.tier, side: .landscape)
        return NavigationLink(value: w) {
            ZStack(alignment: .bottomLeading) {
                Color.black
                CoverImage(urls: urls, maxPixel: 900)
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipped()
                LinearGradient(
                    colors: [.clear, .black.opacity(0.22), .black.opacity(0.88)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("最新高分")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.ultraThinMaterial, in: Capsule())
                        Text("TOP \(idx + 1)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Color.pink.opacity(0.88), in: Capsule())
                        Spacer()
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow)
                            Text(String(format: "%.2f", w.s))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                    Text(w.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 8) {
                        Text(w.k).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                        if !w.r.isEmpty {
                            Text(w.r).font(.system(size: 10, weight: .bold)).foregroundStyle(.pink)
                        }
                        Text("\(w.n) 人评分").font(.system(size: 10)).foregroundStyle(.white.opacity(0.65))
                    }
                }
                .padding(14)
                .padding(.bottom, 8)
            }
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.14), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 继续播放

    private var continueItems: [(PlaybackRecord, Work)] {
        var out: [(PlaybackRecord, Work)] = []
        for rec in history.items where rec.fraction < 0.97 {
            if let w = store.workByCode(rec.code) {
                out.append((rec, w))
            }
            if out.count >= 10 { break }
        }
        return out
    }

    @ViewBuilder
    private var continueSection: some View {
        let items = continueItems
        if !items.isEmpty {
            let cardW = max(150, (UIScreen.main.bounds.width - 32 - 14) / 2)
            VStack(alignment: .leading, spacing: 10) {
                Text("继续播放")
                    .font(.system(size: 20, weight: .bold))
                    .padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, pair in
                            continueCard(pair.0, pair.1, width: cardW)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
    }

    private func continueTimeText(_ rec: PlaybackRecord) -> String {
        if rec.duration > 1 {
            return fmtTime(rec.progress) + " / " + fmtTime(rec.duration)
        }
        return fmtTime(rec.progress)
    }

    private func continueCard(_ rec: PlaybackRecord, _ w: Work, width: CGFloat) -> some View {
        let urls = APIClient.shared.coverCandidates(w, covers: store.covers, tier: prefs.tier, side: .landscape)
        let imgH = width * 9 / 16
        return NavigationLink(value: w) {
            VStack(spacing: 6) {
                ZStack(alignment: .bottom) {
                    Color.black
                    CoverImage(urls: urls, maxPixel: 720)
                        .frame(width: width, height: imgH)
                        .clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                        .frame(height: imgH * 0.45)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                    if rec.progress > 1 && rec.duration > 1 {
                        Text(continueTimeText(rec))
                            .font(.system(size: 9, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.45), in: Capsule())
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(6)
                    }
                }
                .frame(width: width, height: imgH)
                .overlay(alignment: .bottomLeading) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.30)).frame(height: 3)
                            Capsule().fill(Color.pink).frame(width: max(rec.progress > 1 ? 4 : 0, geo.size.width * CGFloat(rec.fraction)), height: 3)
                        }
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Text(w.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
                Text(String(w.d.prefix(4)))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(width: width)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                history.remove(rec.code)
            } label: {
                Label("移除观看记录", systemImage: "trash")
            }
        }
    }

    private var activeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let ai = filters.actor, let a = store.actors[safe: ai] {
                    filterChip("演员：\(a.n)") { filters.actor = nil }
                }
                if !filters.year.isEmpty { filterChip("年份：\(filters.year)") { filters.year = "" } }
                if !filters.res.isEmpty { filterChip("清晰度：\(filters.res)") { filters.res = "" } }
                if filters.ver != 0 { filterChip("版本：\(filters.ver == 1 ? "无水印" : "普通")") { filters.ver = 0 } }
                if !filters.st.isEmpty {
                    filterChip("状态：\(filters.st == "ok" ? "已入库" : (filters.st == "mid" ? "离线中" : "未离线"))") { filters.st = "" }
                }
                if !filters.maker.isEmpty { filterChip("片商：\(filters.maker)") { filters.maker = "" } }
                if !filters.series.isEmpty { filterChip("系列：\(filters.series)") { filters.series = "" } }
                if filters.onlyFav { filterChip("仅看收藏") { filters.onlyFav = false } }
                if !filters.query.isEmpty { filterChip("搜索：\(filters.query)") { filters.query = "" } }
                Button("清空") { resetFilters() }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.pink)
                    .padding(.leading, 4)
            }
            .padding(.horizontal, 14)
        }
    }

    private func filterChip(_ text: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Text(text).font(.caption2).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.pink.opacity(0.16)))
        .foregroundStyle(.pink)
    }

    private func resetFilters() {
        let sort = filters.sort
        filters = WallFilters(sort: sort)
    }

    private func errorBanner(_ err: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("联网失败，请检查网络通道").font(.caption.weight(.semibold))
                Text("\(err) · 可在底部「设置」切换通道").font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("重试") { Task { await store.load(force: true) } }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.pink)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.10), lineWidth: 0.8))
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    // MARK: - 滚动行为

    private func handleScroll(_ oldValue: CGFloat, _ newValue: CGFloat) {
        guard abs(newValue - oldValue) > 6 else { return }
        if newValue > oldValue && newValue > 60 {
            if !chrome.hideTabBar { chrome.hideTabBar = true }
            if !chrome.hideTopBar { chrome.hideTopBar = true }
        } else if newValue < oldValue || newValue <= 24 {
            if chrome.hideTabBar { chrome.hideTabBar = false }
            if chrome.hideTopBar { chrome.hideTopBar = false }
        }
    }

    private func onCardAppear(_ idx: Int) {
        if idx >= shown - 10 && shown < list.count {
            loadMore()
        }
    }

    private func loadMore() {
        let old = shown
        shown = min(shown + 36, list.count)
        prefetch(from: old, count: 36)
    }

    // MARK: - 顶栏

    // MARK: - 右上角玻璃按钮条（下滑自动隐藏）

    private var topRightBar: some View {
        HStack(spacing: 2) {
            barButton(store.user == nil ? "person.crop.circle" : "person.crop.circle.fill",
                      tint: store.user == nil ? Color.primary : Color.pink) { showAccount = true }
            barButton(prefs.coverMode == .landscape ? "rectangle" : "rectangle.portrait",
                      tint: Color.primary) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    prefs.coverMode = prefs.coverMode == .landscape ? .portrait : .landscape
                }
            }
            barButton("slider.horizontal.3", tint: Color.primary) { showLayout = true }
            barButton("line.3.horizontal.decrease", tint: filters.hasActiveFilters ? Color.pink : Color.primary) { showFilters = true }
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }

    private func barButton(_ icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(Circle().fill(.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 卡片

    private func card(_ w: Work) -> some View {
        NavigationLink(value: w) {
            WallCardBody(
                work: w,
                urls: coverURLs(w),
                ratio: prefs.cardRatio,
                isLandscape: prefs.coverMode == .landscape,
                maxPixel: prefs.coverMode == .landscape ? 640 : 460,
                isFav: store.fav.contains(w.k)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { store.toggleFav(w.k) } label: {
                Label(store.fav.contains(w.k) ? "取消收藏" : "收藏",
                      systemImage: store.fav.contains(w.k) ? "heart.slash" : "heart")
            }
            Button { UIPasteboard.general.string = w.k } label: {
                Label("复制番号", systemImage: "doc.on.doc")
            }
            if let link = URL(string: "https://www.javbus.com/" + w.k) {
                Link("JavBus 查看", destination: link)
            }
        }
    }

    private func coverURLs(_ w: Work) -> [URL] {
        let side: CoverSide = prefs.coverMode == .landscape ? .landscape : .portrait
        return APIClient.shared.coverCandidates(w, covers: store.covers, tier: prefs.tier, side: side)
    }
}

/// 海报卡片：渐变遮罩承载评分/标题（无实时模糊、无阴影，保证 120fps 滑动）
struct WallCardBody: View {
    let work: Work
    let urls: [URL]
    let ratio: CGFloat
    let isLandscape: Bool
    let maxPixel: CGFloat
    let isFav: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(.systemGray6).opacity(0.5)
            CoverImage(urls: urls, maxPixel: maxPixel)
                .aspectRatio(ratio, contentMode: .fit)
            LinearGradient(
                colors: [.clear, .black.opacity(0.10), .black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.yellow)
                    Text(String(format: "%.2f", work.s))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer(minLength: 2)
                    if work.n > 0 {
                        Text("\(work.n)人")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                Text(work.title)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.bottom, 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .topLeading) { badge(work.k, color: .black.opacity(0.62)) }
        .overlay(alignment: .topTrailing) {
            if !work.r.isEmpty {
                badge(work.r, color: work.r == "4K" ? .pink : .black.opacity(0.62))
            }
        }
        .overlay(alignment: .bottomLeading) {
            if isFav {
                Image(systemName: "heart.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.pink)
                    .padding(6)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.white.opacity(0.10), lineWidth: 0.8)
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color, in: Capsule())
            .foregroundStyle(.white)
            .padding(5)
    }
}
