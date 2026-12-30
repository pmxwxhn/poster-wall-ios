import SwiftUI
import UIKit

struct DetailView: View {
    @EnvironmentObject var store: WallStore
    let work: Work

    @State private var side: CoverSide = .portrait
    @State private var showShots = false
    @State private var showPlaylist = false
    @State private var showPlayer = false
    @State private var showTrailer = false
    @State private var trailerURL: URL?
    @State private var playable = false
    @State private var playableIndex = 0
    @State private var copied = false

    private var detail: WorkDetail? { store.detail[work.k] }
    private var tier: CoverTier { APIClient.shared.imageSaver ? .saver : .quality }
    private var coverURLs: [URL] {
        APIClient.shared.coverCandidates(work, covers: store.covers, tier: tier, side: side)
    }
    private var shotURLs: [URL] { APIClient.shared.shotURLs(detail, code: work.k) }
    private var actorNames: [String] { store.actorNames(work) }
    private var tags: [String] { work.g.split(separator: "|").map(String.init) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                coverBox
                header
                actionRow
                if let d = detail, !d.p.isEmpty {
                    section("简介") { Text(d.p).font(.subheadline).foregroundStyle(.secondary) }
                }
                if actorNames.isEmpty == false {
                    section("演员") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(actorNames, id: \.self) { n in
                                    Text(n).font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(.thinMaterial, in: Capsule())
                                }
                            }
                        }
                    }
                }
                if !tags.isEmpty {
                    section("题材") {
                        Text(tags.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let d = detail, !d.vs.isEmpty {
                    section("版本列表（\(d.vs.count)）") {
                        ForEach(Array(d.vs.enumerated()), id: \.offset) { _, row in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text([row.model, row.res, row.version].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    Text(row.size.isEmpty ? "" : (row.size.contains("G") || row.size.contains("M") ? row.size : row.size + " GB")).font(.caption2).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Text(row.ed2k.isEmpty ? "无 ed2k" : String(row.ed2k.prefix(48)))
                                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer()
                                    if !row.ed2k.isEmpty {
                                        Button("复制") { UIPasteboard.general.string = row.ed2k; copied = true }
                                            .font(.caption2)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                section("链接") {
                    HStack(spacing: 14) {
                        if let d = detail, !d.jd.isEmpty, let u = URL(string: d.jd) { Link("JavDB", destination: u).font(.caption) }
                        if let u = URL(string: "https://www.javbus.com/" + work.k) { Link("JavBus", destination: u).font(.caption) }
                        if !jtSlug(work.k).isEmpty, let u = URL(string: "https://javtrailers.com/video/" + jtSlug(work.k)) {
                            Link("JavTrailers", destination: u).font(.caption)
                        }
                    }
                }
            }
            .padding(14)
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
        .sheet(isPresented: $showShots) { ShotViewer(urls: shotURLs, title: work.k) }
        .sheet(isPresented: $showPlaylist) { PlaylistSheet(targetCode: work.k) }
        .sheet(isPresented: $showPlayer) {
            NavigationStack { StreamPlayerSheet(code: work.k, title: work.title, initialIndex: playableIndex) }
        }
        .sheet(isPresented: $showTrailer) {
            if let u = trailerURL {
                NavigationStack {
                    PlayerView(url: u, title: "\(work.k) 预告")
                        .ignoresSafeArea()
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) { Button("关闭") { showTrailer = false } }
                        }
                }
            }
        }
        .task {
            await store.loadDetail()
            await checkPlayable()
        }
        .alert("已复制", isPresented: $copied) { Button("好", role: .cancel) {} }
    }

    private var coverBox: some View {
        ZStack(alignment: .bottomTrailing) {
            CoverImage(urls: coverURLs, showProgress: true)
                .aspectRatio(side == .portrait ? 2 / 3 : 3 / 2, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Button {
                side = (side == .portrait) ? .landscape : .portrait
            } label: {
                Label(side == .portrait ? "横版" : "竖版", systemImage: "rectangle.3.group")
                    .font(.caption).padding(8).background(.ultraThinMaterial, in: Capsule())
            }
            .padding(10)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(work.title).font(.title3.weight(.semibold))
            if let d = detail, !d.o.isEmpty { Text(d.o).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 12) {
                Label(String(format: "%.2f", work.s), systemImage: "star.fill").foregroundStyle(.yellow)
                Text("\(work.n) 人评分").font(.caption).foregroundStyle(.secondary)
                if !work.r.isEmpty { Text(work.r).font(.caption.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2).background(.pink.opacity(0.18), in: Capsule()).foregroundStyle(.pink) }
                if !work.st.isEmpty { Text(statusLabel(work.st)).font(.caption2).foregroundStyle(.secondary) }
            }
            HStack(spacing: 12) {
                if !work.d.isEmpty { Text("发行 \(work.d)").font(.caption).foregroundStyle(.secondary) }
                if !work.m.isEmpty { Text(work.m).font(.caption).foregroundStyle(.secondary) }
                if work.z > 0 { Text(String(format: "%.1f GB", work.z)).font(.caption).foregroundStyle(.secondary) }
                if let d = detail, !d.rt.isEmpty { Text(d.rt).font(.caption).foregroundStyle(.secondary) }
                if let d = detail, !d.dir.isEmpty { Text("导演 \(d.dir)").font(.caption).foregroundStyle(.secondary) }
                if let d = detail, !d.ser.isEmpty { Text("系列 \(d.ser)").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private var actionRow: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if playable {
                    Button { showPlayer = true } label: {
                        Label("播放", systemImage: "play.circle.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.pink)
                }
                Button { showShots = true } label: {
                    Label("截图", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).disabled(shotURLs.isEmpty)
                Button { showPlaylist = true } label: {
                    Label("片单", systemImage: "list.bullet").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { UIPasteboard.general.string = work.k; copied = true } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.bordered)
            }
            Button("观看预告片") {
                Task {
                    if let r = try? await APIClient.shared.trailer(work.k), let s = r.src,
                       let u = APIClient.shared.absolute(s) {
                        trailerURL = u
                        showTrailer = true
                    }
                }
            }
            .font(.caption)
            .disabled(detail == nil)
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }

    private func statusLabel(_ st: String) -> String {
        switch st { case "ok": return "● 已入库"; case "mid": return "● 离线中"; default: return "○ 未离线" }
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

    private func checkPlayable() async {
        playable = false
        for i in 0..<3 {
            guard let u = APIClient.shared.streamURL(work.k, index: i) else { continue }
            var req = URLRequest(url: u)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 6
            if let (_, resp) = try? await URLSession.shared.data(for: req) {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(code) {
                    playable = true
                    playableIndex = i
                    return
                }
            }
        }
    }
}
