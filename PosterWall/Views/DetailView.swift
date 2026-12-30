import SwiftUI
import UIKit

/// 影片详情：Emby 风格布局，进入即加载全部信息；预览截图分「影片预览截图 / 官方预览截图」双 Tab 内联展示
struct DetailView: View {
    @EnvironmentObject var store: WallStore
    let work: Work

    @State private var side: CoverSide = .landscape
    @State private var showPlaylist = false
    @State private var showPlayer = false
    @State private var showTrailer = false
    @State private var showViewer = false
    @State private var trailerURL: URL?
    @State private var availableSources: [Int] = []
    @State private var copied = false
    @State private var detailReady = false

    @State private var shots = ShotSet()
    @State private var shotsLoading = false
    @State private var shotTab = 0
    @State private var viewerImages: [UIImage] = []
    @State private var viewerIndex = 0
    @State private var viewerTitle = ""

    private var detail: WorkDetail? { store.detail[work.k] }
    private var tier: CoverTier { WallPrefs.shared.tier }
    private var coverURLs: [URL] {
        APIClient.shared.coverCandidates(work, covers: store.covers, tier: tier, side: side)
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                backdrop
                titleBlock
                actionRow
                factsBlock
                genresBlock
                synopsisBlock
                castBlock
                shotsBlock
                versionsBlock
                linksBlock
            }
            .padding(.bottom, 110)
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
        .fullScreenCover(isPresented: $showViewer) {
            ShotViewer(images: viewerImages, title: viewerTitle, startIndex: viewerIndex)
        }
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerScreen(
                title: work.title,
                sourceIndices: availableSources,
                urlFor: { idx in APIClient.shared.streamURL(work.k, index: idx) },
                onClose: { showPlayer = false }
            )
        }
        .fullScreenCover(isPresented: $showTrailer) {
            PlayerScreen(
                title: "\(work.k) 预告",
                sourceIndices: [0],
                urlFor: { _ in trailerURL },
                onClose: { showTrailer = false }
            )
        }
        .task {
            await store.loadDetail()
            detailReady = true
            await checkPlayable()
            shotsLoading = true
            shots = await ShotLoader.load(detail: store.detail[work.k], code: work.k)
            shotsLoading = false
            if shots.movie.isEmpty && !shots.official.isEmpty { shotTab = 1 }
        }
        .alert("已复制", isPresented: $copied) {
            Button("好", role: .cancel) {}
        }
    }

    // MARK: - 顶部大图

    private var backdrop: some View {
        ZStack(alignment: .bottom) {
            ZStack(alignment: .bottomTrailing) {
                CoverImage(urls: coverURLs, showProgress: true, fit: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: 280)
                    .background(Color(.secondarySystemBackground))
                    .clipped()
                Button {
                    side = (side == .landscape) ? .portrait : .landscape
                } label: {
                    Label(side == .landscape ? "竖版" : "横版", systemImage: "rectangle.3.group")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .padding(12)
            }
            LinearGradient(
                colors: [Color(.systemBackground).opacity(0), Color(.systemBackground).opacity(0.85), Color(.systemBackground)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 70)
            .allowsHitTesting(false)
        }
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
            ratingLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    private var ratingLine: some View {
        HStack(spacing: 8) {
            Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
            Text(String(format: "%.2f", work.s)).font(.subheadline.weight(.semibold))
            Text("\(work.n) 人评分").font(.caption).foregroundStyle(.secondary)
            if !work.r.isEmpty { badge(work.r, color: .pink) }
            if !work.st.isEmpty { badge(statusLabel(work.st), color: .secondary) }
            Spacer()
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: - 操作按钮

    private var actionRow: some View {
        HStack(spacing: 10) {
            if !availableSources.isEmpty {
                Button { showPlayer = true } label: {
                    Label("立即播放", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
            }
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
        }
        .padding(.horizontal, 16)
    }

    private func iconAction(_ name: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 42, height: 42)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 信息表（磨砂卡片）

    private var factItems: [(String, String)] {
        var out: [(String, String)] = []
        out.append(("番号", work.k))
        if !work.d.isEmpty { out.append(("发行日期", work.d)) }
        if let d = detail, !d.rt.isEmpty { out.append(("时长", d.rt)) }
        if !work.m.isEmpty { out.append(("片商", work.m)) }
        if let d = detail, !d.dir.isEmpty { out.append(("导演", d.dir)) }
        if let d = detail, !d.ser.isEmpty { out.append(("系列", d.ser)) }
        if work.z > 0 { out.append(("大小", String(format: "%.1f GB", work.z))) }
        if let d = detail, !d.sub.isEmpty { out.append(("字幕", d.sub)) }
        return out
    }

    @ViewBuilder
    private var factsBlock: some View {
        let items = factItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("信息").font(.headline)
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
                .padding(14)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private var genresBlock: some View {
        if !tags.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("题材").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, t in
                            Text(t)
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.thinMaterial, in: Capsule())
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
                Text("简介").font(.headline)
                Text(d.p)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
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
                Text("演员").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(cast.enumerated()), id: \.offset) { _, n in
                            Text(n)
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.thinMaterial, in: Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 预览截图（双 Tab + 网格内联）

    private var shotsBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("预览截图").font(.headline)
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
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(Array(currentShotImages.enumerated()), id: \.offset) { idx, img in
                        Button {
                            openViewer(idx)
                        } label: {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(height: 96)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .clipped()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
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
            .background(shotTab == idx ? Color.pink.opacity(0.18) : Color.clear, in: Capsule())
            .foregroundStyle(shotTab == idx ? Color.pink : Color.secondary)
            .background(.thinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func openViewer(_ idx: Int) {
        viewerImages = currentShotImages
        viewerIndex = idx
        viewerTitle = "\(work.k) · \(shotTab == 0 ? "影片截图" : "官方截图")"
        showViewer = true
    }

    // MARK: - 资源版本

    @ViewBuilder
    private var versionsBlock: some View {
        if let d = detail, !d.vs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("资源版本（\(d.vs.count)）").font(.headline)
                ForEach(Array(d.vs.enumerated()), id: \.offset) { _, row in
                    versionRow(row)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func versionRow(_ row: VersionRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(row.model.isEmpty ? "资源" : row.model)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.pink.opacity(0.16), in: Capsule())
                    .foregroundStyle(.pink)
                Text([row.res, row.version].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                Spacer()
                Text(sizeText(row.size)).font(.caption2).foregroundStyle(.secondary)
            }
            if !row.ed2k.isEmpty {
                HStack {
                    Text(row.ed2k)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("复制 ed2k") {
                        UIPasteboard.general.string = row.ed2k
                        copied = true
                    }
                    .font(.caption2)
                }
            }
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func sizeText(_ s: String) -> String {
        if s.isEmpty { return "" }
        if s.contains("G") || s.contains("M") { return s }
        return s + " GB"
    }

    // MARK: - 外链

    private var linksBlock: some View {
        HStack(spacing: 12) {
            if let d = detail, !d.jd.isEmpty, let u = URL(string: d.jd) {
                linkChip("JavDB", u)
            }
            if let u = URL(string: "https://www.javbus.com/" + work.k) {
                linkChip("JavBus", u)
            }
            if !jtSlug(work.k).isEmpty, let u = URL(string: "https://javtrailers.com/video/" + jtSlug(work.k)) {
                linkChip("JavTrailers", u)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    private func linkChip(_ title: String, _ url: URL) -> some View {
        Link(destination: url) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.thinMaterial, in: Capsule())
        }
    }

    // MARK: - 逻辑

    private func statusLabel(_ st: String) -> String {
        switch st {
        case "ok": return "已入库"
        case "mid": return "离线中"
        default: return "未离线"
        }
    }

    private func jtSlug(_ code: String) -> String {
        let m = try? NSRegularExpression(pattern: "^([A-Za-z]+)-?(\\d+)$")
        let ns = code as NSString
        guard let match = m?.firstMatch(in: code, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3 else { return "" }
        let letters = ns.substring(with: match.range(at: 1)).uppercased()
        let digits = ns.substring(with: match.range(at: 2))
        let num = digits.count >= 5 ? digits : String(repeating: "0", count: 5 - digits.count) + digits
        var r = letters.lowercased() + num
        if letters == "ABF" { r = "118" + r }
        else if letters.count >= 5 { r = "1" + r }
        return r
    }

    private func openTrailer() {
        Task {
            if let r = try? await APIClient.shared.trailer(work.k),
               let s = r.src,
               let u = APIClient.shared.absolute(s) {
                trailerURL = u
                showTrailer = true
            }
        }
    }

    private func checkPlayable() async {
        var found: [Int] = []
        for i in 0..<6 {
            guard let u = APIClient.shared.streamURL(work.k, index: i) else { break }
            var req = URLRequest(url: u)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 6
            if let (_, resp) = try? await URLSession.shared.data(for: req) {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(code) { found.append(i) }
            }
        }
        availableSources = found
    }
}
