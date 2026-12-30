import Foundation
import SwiftUI

enum SortMode: String, CaseIterable, Identifiable {
    case score = "score"
    case votes = "votes"
    case date = "date"
    case new = "new"
    case rand = "rand"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .score: return "评分"
        case .votes: return "评分人数"
        case .date: return "发行日期"
        case .new: return "最新入库"
        case .rand: return "随机"
        }
    }
}

struct WallFilters: Equatable {
    var query: String = ""
    var actor: Int? = nil
    var year: String = ""
    var res: String = ""
    var ver: Int = 0          // 1 = 无水印(selfmade), 2 = 普通
    var st: String = ""       // ok / mid / no
    var maker: String = ""
    var series: String = ""
    var director: String = ""
    var genre: String = ""
    var onlyFav: Bool = false
    var sort: SortMode = .votes

    var hasActiveFilters: Bool {
        actor != nil || !year.isEmpty || !res.isEmpty || ver != 0 || !st.isEmpty || !maker.isEmpty || !series.isEmpty || !director.isEmpty || !genre.isEmpty || onlyFav
    }
}

struct SubtitleTrack: Codable, Hashable, Identifiable {
    let label: String
    let path: String
    var id: String { path + "|" + label }
}

struct PlaySource: Codable, Identifiable, Hashable {
    let id: Int
    let ext: String
    let name: String
    let hasSub: Bool
    let subs: [SubtitleTrack]

    init(id: Int, ext: String, name: String, hasSub: Bool, subs: [SubtitleTrack] = []) {
        self.id = id
        self.ext = ext
        self.name = name
        self.hasSub = hasSub
        self.subs = subs
    }

    enum CodingKeys: String, CodingKey { case id, ext, name, hasSub, subs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        ext = (try? c.decode(String.self, forKey: .ext)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        subs = (try? c.decode([SubtitleTrack].self, forKey: .subs)) ?? []
        hasSub = (try? c.decode(Bool.self, forKey: .hasSub)) ?? !subs.isEmpty
    }
}

struct PlayResponse: Decodable {
    let plays: [String: [PlaySourceRaw]]
}

struct PlaySourceRaw: Decodable {
    let ext: String
    let url: String
    let name: String
    let subs: [SubtitleTrack]

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        ext = (try? c.decode(String.self)) ?? ""
        url = (try? c.decode(String.self)) ?? ""
        name = (try? c.decode(String.self)) ?? ""
        var tracks: [SubtitleTrack] = []
        if !c.isAtEnd, let arr = try? c.decode([[String]].self) {
            for row in arr where row.count >= 2 {
                tracks.append(SubtitleTrack(label: row[0], path: row[1]))
            }
        }
        subs = tracks
    }
}

struct PlaySource: Codable, Identifiable, Hashable {
    let id: Int
    let ext: String
    let name: String
    let hasSub: Bool
}

struct PlayResponse: Decodable {
    let plays: [String: [PlaySourceRaw]]
}

struct PlaySourceRaw: Decodable {
    let ext: String
    let url: String
    let name: String
    let hasSub: Bool

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        ext = (try? c.decode(String.self)) ?? ""
        url = (try? c.decode(String.self)) ?? ""
        name = (try? c.decode(String.self)) ?? ""
        hasSub = !c.isAtEnd
    }
}

@MainActor
final class WallStore: ObservableObject {
    static let shared = WallStore()
    private let api = APIClient.shared

    @Published var manifest: Manifest?
    @Published var works: [Work] = []
    @Published var actors: [Actor] = []
    @Published var covers: CoversMap = [:]
    @Published var detail: DetailMap = [:]
    @Published var playSources: [String: [PlaySource]] = [:]
    @Published var status: [String: String] = [:]
    @Published var fav: Set<String> = []
    @Published var playlists: [Playlist] = []
    @Published var user: WallUser?
    @Published var isLoading = false
    @Published var loadingText = ""
    @Published var errorMessage: String?

    private var haystack: [String] = []
    private var titleLower: [String] = []
    private var byCode: [String: Work] = [:]
    private var actorIndexMap: [String: Int] = [:]
    private var cacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("pw_wall", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private init() {}

    // MARK: - 本地缓存

    private func cacheFile(_ name: String) -> URL { cacheDir.appendingPathComponent(name) }

    private func cachedJSON<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: cacheFile(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func saveCache(_ name: String, _ data: Data) {
        try? data.write(to: cacheFile(name), options: .atomic)
    }

    func clearCache() {
        for n in ["manifest.json", "index.json", "actors.json", "covers.json", "detail.json", "plays.json", "plays_v2.json"] {
            try? FileManager.default.removeItem(at: cacheFile(n))
        }
    }

    /// 从本地缓存直接恢复（离线可用），成功返回 true
    func loadCached() -> Bool {
        // 缓存文件保存的是数组（encode(ir.works) / encode(ar.actors)），此前误按包装对象解码导致永远命中失败
        guard let w: [Work] = cachedJSON("index.json"),
              let a: [Actor] = cachedJSON("actors.json"),
              let m: Manifest = cachedJSON("manifest.json") else { return false }
        manifest = m
        works = w
        actors = a
        covers = cachedJSON("covers.json") ?? [:]
        playSources = cachedJSON("plays_v2.json") ?? [:]
        buildHaystack()
        return true
    }

    // MARK: - 数据加载

    func load(force: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        loadingText = "连接服务器…"
        defer { isLoading = false }
        do {
            _ = await api.resolve(force: force)
            loadingText = "检查数据版本…"
            let remote: Manifest = try await api.request("/wall-data/manifest.json", cache: .reloadIgnoringLocalCacheData)
            let local: Manifest? = cachedJSON("manifest.json")

            if !force, let local = local, local.v == remote.v,
               let w: [Work] = cachedJSON("index.json"),
               let a: [Actor] = cachedJSON("actors.json") {
                manifest = remote
                works = w
                actors = a
                covers = cachedJSON("covers.json") ?? [:]
                playSources = cachedJSON("plays_v2.json") ?? [:]
                buildHaystack()
                loadingText = "同步账号状态…"
                await refreshUserState()
                await refreshStatus()
                return
            }

            let v = "?v=\(remote.v)"
            loadingText = "加载作品索引…"
            async let idx: IndexResponse = api.request("/wall-data/index.json" + v)
            async let act: ActorsResponse = api.request("/wall-data/actors.json" + v)
            async let cov: CoversMap = api.request("/wall-data/covers.json")

            let (ir, ar, cr) = try await (idx, act, cov)
            works = ir.works
            actors = ar.actors
            covers = cr
            manifest = remote
            buildHaystack()

            if let d = try? JSONEncoder().encode(ir.works) { saveCache("index.json", d) }
            if let d = try? JSONEncoder().encode(ar.actors) { saveCache("actors.json", d) }
            if let d = try? JSONEncoder().encode(cr) { saveCache("covers.json", d) }
            if let d = try? JSONEncoder().encode(remote) { saveCache("manifest.json", d) }

            loadingText = "同步账号状态…"
            await refreshUserState()
            await refreshStatus()
            // 后台预热详情与播放源，不阻塞首屏
            Task { await loadDetail() }
            Task { await loadPlayMap(v: remote.v) }
        } catch {
            errorMessage = "\(error.localizedDescription)\n当前入口：\(api.currentBaseString)"
        }
    }

    func loadDetail() async {
        guard detail.isEmpty, let v = manifest?.v else { return }
        let file = cacheFile("detail.json")
        let cached: DetailMap? = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(DetailMap.self, from: data)
        }.value
        if let c = cached, !c.isEmpty {
            detail = c
            return
        }
        do {
            let d: DetailMap = try await api.request("/wall-data/detail.json?v=\(v)")
            detail = d
            let data = try? JSONEncoder().encode(d)
            Task.detached(priority: .utility) {
                if let data = data { try? data.write(to: file, options: .atomic) }
            }
        } catch {
            // 详情失败不影响主墙
        }
    }

    func refreshStatus() async {
        if let s: StatusResponse = try? await api.request("/api/wall/status", cache: .reloadIgnoringLocalCacheData) {
            status = s.st
        }
    }

    /// 播放源（/wall-data/play.json，key 为 norm 后的番号）：用于播放器显示源名称与直接切换
    func loadPlayMap(v: Int? = nil) async {
        if !playSources.isEmpty { return }
        if let cached: [String: [PlaySource]] = cachedJSON("plays_v2.json"), !cached.isEmpty {
            playSources = cached
        }
        let ver = v ?? manifest?.v ?? 0
        let path = ver > 0 ? "/wall-data/play.json?v=\(ver)" : "/wall-data/play.json"
        if let resp: PlayResponse = try? await api.request(path) {
            var out: [String: [PlaySource]] = [:]
            for (code, arr) in resp.plays {
                var list: [PlaySource] = []
                for (i, s) in arr.enumerated() where !s.url.isEmpty {
                    list.append(PlaySource(id: i, ext: s.ext, name: s.name, hasSub: !s.subs.isEmpty, subs: s.subs))
                }
                if !list.isEmpty { out[code] = list }
            }
            playSources = out
            if let d = try? JSONEncoder().encode(out) { saveCache("plays_v2.json", d) }
        }
    }

    func refreshUserState() async {
        guard api.savedUsername.isEmpty == false else {
            user = nil; fav = []; playlists = []
            return
        }
        if let s: WallState = try? await api.request("/api/wall/state", cache: .reloadIgnoringLocalCacheData) {
            user = s.user
            fav = Set(s.fav)
            playlists = s.lists
        }
    }

    func signIn(_ username: String, _ password: String) async -> String? {
        do {
            if try await api.login(username, password) {
                api.savedUsername = username
                api.savedPassword = password
                await refreshUserState()
                return nil
            }
            return "口令或账号不正确"
        } catch {
            return error.localizedDescription
        }
    }

    func signOut() async {
        await api.logout()
        Keychain.delete("pw.user")
        Keychain.delete("pw.pass")
        user = nil; fav = []; playlists = []
    }

    // MARK: - 收藏 / 片单

    func toggleFav(_ code: String) {
        let on = !fav.contains(code)
        if on { fav.insert(code) } else { fav.remove(code) }
        Task {
            let res: OKResponse? = try? await api.request("/api/wall/fav", method: "POST",
                body: ["code": code, "on": on])
            if res?.ok != true { await MainActor.run { if on { fav.remove(code) } else { fav.insert(code) } } }
        }
    }

    func createPlaylist(name: String, code: String? = nil) async -> Bool {
        var body: [String: Any] = ["name": name]
        if let code = code { body["code"] = code }
        let res: OKResponse? = try? await api.request("/api/wall/playlists", method: "POST", body: body)
        if res?.ok == true { await refreshUserState(); return true }
        return false
    }

    func addToPlaylist(id: Int, code: String) async -> Bool {
        let res: OKResponse? = try? await api.request("/api/wall/playlists/\(id)/items", method: "POST", body: ["code": code])
        return res?.ok == true
    }

    func removeFromPlaylist(id: Int, code: String) async -> Bool {
        let enc = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        let res: OKResponse? = try? await api.request("/api/wall/playlists/\(id)/items/\(enc)", method: "DELETE")
        return res?.ok == true
    }

    func playlistCodes(_ id: Int) async -> [String] {
        let res: PlaylistDetail? = try? await api.request("/api/wall/playlists/\(id)")
        return res?.codes ?? []
    }

    // MARK: - 检索 / 筛选（对齐 wall.js computeList）

    private func buildHaystack() {
        let names = actors.map { $0.n }
        haystack = works.map { w in
            let an = w.a.compactMap { names[safe: $0] }.joined(separator: " ")
            return "\(w.k) \(w.t) \(w.m) \(an) \(w.g)".lowercased()
        }
    }

    func actorNames(_ work: Work) -> [String] {
        work.a.compactMap { actors[safe: $0]?.n }
    }

    func filtered(_ f: WallFilters) -> [Work] {
        let qs = f.query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().split(separator: " ").map(String.init)
        let actorNameLower: String = {
            guard let ai = f.actor, let a = actors[safe: ai] else { return "" }
            return a.n.lowercased()
        }()
        var out: [Work] = []
        out.reserveCapacity(works.count)
        for i in works.indices {
            let w = works[i]
            if !qs.isEmpty {
                let h = haystack[safe: i] ?? ""
                var hit = true
                for q in qs where !h.contains(q) { hit = false; break }
                if !hit { continue }
            }
            if let a = f.actor {
                if !w.a.contains(a) {
                    // 数据侧有约 300 位演员（count>0）未把索引写入作品 a 数组，回退按标题中的演员名匹配
                    if actorNameLower.isEmpty || !(titleLower[safe: i]?.contains(actorNameLower) ?? false) { continue }
                }
            }
            if !f.year.isEmpty && !w.d.hasPrefix(f.year) { continue }
            if !f.res.isEmpty && w.r != f.res { continue }
            if f.ver != 0 && (w.vf & f.ver) == 0 { continue }
            if !f.st.isEmpty && w.st != f.st { continue }
            if !f.maker.isEmpty && w.m != f.maker { continue }
            if !f.series.isEmpty && (detail[w.k]?.ser ?? "") != f.series { continue }
            if !f.director.isEmpty && (detail[w.k]?.dir ?? "") != f.director { continue }
            if !f.genre.isEmpty && !w.g.split(separator: "|").contains(where: { String($0) == f.genre }) { continue }
            if f.onlyFav && !fav.contains(w.k) { continue }
            out.append(w)
        }
        switch f.sort {
        case .score: out.sort { $0.s != $1.s ? $0.s > $1.s : $0.n > $1.n }
        case .votes: out.sort { $0.n != $1.n ? $0.n > $1.n : $0.s > $1.s }
        case .date:  out.sort { $0.d != $1.d ? $0.d > $1.d : $0.s > $1.s }
        case .new:   out.sort { $0.ad != $1.ad ? $0.ad > $1.ad : $0.adt > $1.adt }
        case .rand:  out.shuffle()
        }
        return out
    }

    var years: [String] {
        Array(Set(works.map { String($0.d.prefix(4)) }.filter { $0.count == 4 })).sorted(by: >)
    }
    var resolutions: [String] {
        Array(Set(works.map { $0.r }.filter { !$0.isEmpty })).sorted()
    }
    var makers: [(String, Int)] {
        var m: [String: Int] = [:]
        for w in works where !w.m.isEmpty { m[w.m, default: 0] += 1 }
        return m.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
    }

    /// 系列列表（来自 detail.ser，与 web 端一致：仅保留 >=2 部的系列，按作品数降序）
    var seriesList: [(String, Int)] {
        var m: [String: Int] = [:]
        for (_, d) in detail where !d.ser.isEmpty { m[d.ser, default: 0] += 1 }
        return m.filter { $0.value >= 2 }.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
    }

    func workByCode(_ code: String) -> Work? { byCode[code] }
    func actorIndex(named name: String) -> Int? { actorIndexMap[name] }

    /// 主页轮播：最新入库（按入库时间倒序取前 160）中评分最高的 10 部
    var carouselWorks: [Work] {
        let newest = works.sorted {
            $0.ad != $1.ad ? $0.ad > $1.ad : $0.adt > $1.adt
        }.prefix(200)
        let withCover = newest.filter { w in
            w.s > 0 && (covers[w.k] != nil || w.big == 1 || w.th == 1 || !w.c.isEmpty)
        }
        return Array(
            withCover.sorted { $0.s != $1.s ? $0.s > $1.s : $0.n > $1.n }.prefix(10)
        )
    }
}
