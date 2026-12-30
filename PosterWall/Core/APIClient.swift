import Foundation

enum EndpointMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case lan = "lan"
    case wan = "wan"
    case custom = "custom"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "自动（局域网优先）"
        case .lan: return "局域网"
        case .wan: return "公网（隧道 / Tailscale）"
        case .custom: return "自定义地址"
        }
    }
}

enum CoverTier {
    case quality
    case saver
}

enum CoverSide {
    case portrait
    case landscape
}

/// 探测用：不跟随 302（公网网关未登录会 302 到登录页，跟随会多做一次页面请求且拖慢探测）
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class APIClient {
    static let shared = APIClient()

    let defaultLAN = "http://192.168.31.49:8730"
    private let cfg = URLSessionConfiguration.default
    private let probeDelegate = NoRedirectDelegate()
    private lazy var probeSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 12
        return URLSession(configuration: c, delegate: self.probeDelegate, delegateQueue: nil)
    }()
    private var activeBase: URL
    private var isResolving = false

    var baseURL: URL { activeBase }
    var mode: EndpointMode {
        get { EndpointMode(rawValue: UserDefaults.standard.string(forKey: "pw.endpoint.mode") ?? "") ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "pw.endpoint.mode"); Task { _ = await resolve() } }
    }
    var wanAddress: String {
        get { Keychain.get("pw.wan") ?? "http://zhouzq.asia:8899" }
        set { Keychain.set(newValue, for: "pw.wan") }
    }
    var customAddress: String {
        get { Keychain.get("pw.custom") ?? "" }
        set { Keychain.set(newValue, for: "pw.custom") }
    }
    var savedUsername: String {
        get { Keychain.get("pw.user") ?? "" }
        set { Keychain.set(newValue, for: "pw.user") }
    }
    var savedPassword: String {
        get { Keychain.get("pw.pass") ?? "" }
        set { Keychain.set(newValue, for: "pw.pass") }
    }
    var imageSaver: Bool {
        get { UserDefaults.standard.bool(forKey: "pw.image.saver") }
        set { UserDefaults.standard.set(newValue, forKey: "pw.image.saver") }
    }
    var lastGoodBase: String {
        get { UserDefaults.standard.string(forKey: "pw.last_good_base") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "pw.last_good_base") }
    }
    var hasSavedCredentials: Bool { !savedUsername.isEmpty && !savedPassword.isEmpty }
    var currentBaseString: String { activeBase.absoluteString }

    private init() {
        cfg.httpCookieStorage = .shared
        cfg.urlCache = URLCache(memoryCapacity: 80 * 1024 * 1024,
                                diskCapacity: 500 * 1024 * 1024,
                                diskPath: "pw_urlcache")
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 120
        activeBase = URL(string: Self.normalize("http://192.168.31.49:8730"))!
        // 一次性迁移：旧版本引导流程会把模式强制写成 custom，导致旧地址失效后一直 404
        if !UserDefaults.standard.bool(forKey: "pw.migrated.endpoint.v1") {
            if EndpointMode(rawValue: UserDefaults.standard.string(forKey: "pw.endpoint.mode") ?? "") == .custom {
                UserDefaults.standard.set(EndpointMode.auto.rawValue, forKey: "pw.endpoint.mode")
            }
            UserDefaults.standard.set(true, forKey: "pw.migrated.endpoint.v1")
        }
        if let saved = UserDefaults.standard.string(forKey: "pw.last_good_base"), !saved.isEmpty,
           let u = URL(string: Self.normalize(saved)) {
            activeBase = u
        }
    }

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "http://192.168.31.49:8730" }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") { s = "http://" + s }
        while s.hasSuffix("/") { s = String(s.dropLast()) }
        return s
    }

    var session: URLSession { URLSession(configuration: cfg) }

    // MARK: - 入口探测

    /// 启动快速路径用：临时指定当前 base，不持久化、不改写用户选择的入口模式
    func setStartupBase(_ raw: String) {
        if let u = URL(string: Self.normalize(raw)) { activeBase = u }
    }

    private func lanURL() -> URL { URL(string: Self.normalize(defaultLAN))! }
    private func wanURL() -> URL? {
        guard !wanAddress.isEmpty else { return nil }
        return URL(string: Self.normalize(wanAddress))
    }

    @discardableResult
    func resolve(force: Bool = false) async -> URL {
        if isResolving && !force { return activeBase }
        isResolving = true
        defer { isResolving = false }

        let m = mode
        func probeLAN() async -> Bool {
            await probe(lanURL(), timeout: 1.6, attempts: 1)
        }
        func probeWAN(_ u: URL) async -> Bool {
            await probe(u, timeout: 5.0, attempts: 2)
        }

        var chosen: URL?
        var didFallback = false
        switch m {
        case .lan:
            if await probeLAN() { chosen = lanURL() }
        case .wan:
            if let w = wanURL(), await probeWAN(w) { chosen = w }
        case .custom:
            if !customAddress.isEmpty, let c = URL(string: Self.normalize(customAddress)), await probeWAN(c) {
                chosen = c
            }
        case .auto:
            if await probeLAN() { chosen = lanURL() }
            else if let w = wanURL(), await probeWAN(w) { chosen = w }
        }

        // 指定入口不可用时回退到自动候选（局域网 → 公网），并自愈恢复自动模式
        if chosen == nil && m != .auto {
            didFallback = true
            if await probeLAN() {
                chosen = lanURL()
            } else if let w = wanURL(), w.absoluteString != lanURL().absoluteString, await probeWAN(w) {
                chosen = w
            }
        }

        if let c = chosen {
            activeBase = c
            lastGoodBase = c.absoluteString
            if didFallback && m != .auto {
                UserDefaults.standard.set(EndpointMode.auto.rawValue, forKey: "pw.endpoint.mode")
            }
            return activeBase
        }
        // 全部不可达：保留上次成功地址，后台刷新失败由首页提示条告知并提供重试
        if !lastGoodBase.isEmpty, let lg = URL(string: Self.normalize(lastGoodBase)) {
            activeBase = lg
        } else if m == .auto {
            activeBase = lanURL()
        }
        return activeBase
    }

    /// 公网口令网关登录：设置 jw_pub Cookie。局域网无此路由时会静默失败，不影响使用
    func gatewayLogin(_ username: String, _ password: String) async -> Bool {
        guard let u = absolute("/api/access/login") else { return false }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["username": username, "password": password, "code": password]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return false }
        req.httpBody = data
        guard let (respData, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
        if let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
           let ok = obj["ok"] as? Bool { return ok }
        return true
    }

    func probe(_ url: URL, timeout: TimeInterval = 4.0, attempts: Int = 2) async -> Bool {
        let u = url.appendingPathComponent("wall-data/manifest.json")
        for attempt in 0..<max(1, attempts) {
            var req = URLRequest(url: u)
            req.timeoutInterval = timeout
            req.cachePolicy = .reloadIgnoringLocalCacheData
            if let (_, resp) = try? await probeSession.data(for: req) {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                // 200/3xx/401/403 都说明服务在线（302=公网口令网关，不跟随重定向）
                if code == 200 || code == 301 || code == 302 || code == 307 || code == 308 || code == 401 || code == 403 {
                    return true
                }
            }
            if attempt + 1 < attempts {
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        return false
    }


    // MARK: - 通用请求（401 自动重登并重试一次）

    enum APIError: LocalizedError {
        case badURL(String)
        case http(Int, String)
        case needAuth
        var errorDescription: String? {
            switch self {
            case .badURL(let s): return "地址无效：\(s)"
            case .http(let c, let m): return "HTTP \(c)：\(m)"
            case .needAuth: return "需要访问口令，请到「设置」登录"
            }
        }
    }

    func request<T: Decodable>(
        _ path: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        cache: URLRequest.CachePolicy = .useProtocolCachePolicy,
        retryAuth: Bool = true
    ) async throws -> T {
        guard let url = absolute(path) else { throw APIError.badURL(path) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = cache
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        let head = String(data: data.prefix(400), encoding: .utf8)?.lowercased() ?? ""
        let looksHTML = (http?.mimeType?.contains("html") ?? false) || head.contains("<html")

        if code == 401 {
            if retryAuth, !savedUsername.isEmpty, !savedPassword.isEmpty {
                if try await login(savedUsername, savedPassword) {
                    return try await request(path, method: method, body: body, cache: cache, retryAuth: false)
                }
            }
            throw APIError.needAuth
        }
        // 公网网关会把未验证请求重定向到 /access.html（200 HTML）或返回 401 NEED_AUTH
        if looksHTML && retryAuth && !savedUsername.isEmpty && !savedPassword.isEmpty {
            if await gatewayLogin(savedUsername, savedPassword) {
                return try await request(path, method: method, body: body, cache: cache, retryAuth: false)
            }
        }
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            let clean = msg.replacingOccurrences(of: "\n", with: " ")
            throw APIError.http(code, clean.isEmpty ? "请求失败" : String(clean.prefix(160)))
        }
        if looksHTML {
            throw APIError.http(code, "返回了登录页，公网访问口令未通过，请在右上角账号处重新登录")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func login(_ username: String, _ password: String) async throws -> Bool {
        // 公网入口先过口令网关（/api/access/login → jw_pub Cookie），局域网无此路由会静默跳过
        _ = await gatewayLogin(username, password)
        let ok: OKResponse = try await request("/api/wall/login", method: "POST",
            body: ["username": username, "password": password], retryAuth: false)
        return ok.ok
    }

    func logout() async {
        let res: OKResponse? = try? await request("/api/wall/logout", method: "POST", body: [:], retryAuth: false)
        _ = res
    }

    // MARK: - 资源 URL（严格复用现有 /wall-data 与 /wall-thumbs-big 规则）

    func absolute(_ rel: String) -> URL? {
        if rel.hasPrefix("http://") || rel.hasPrefix("https://") {
            return URL(string: rel)
        }
        // 拆分路径与查询串，避免把 "?" 编码成 "%3F"（Foundation 的 appendingPathComponent 会误编码）
        var path = rel
        var query = ""
        if let qi = rel.firstIndex(of: "?") {
            path = String(rel[..<qi])
            query = String(rel[rel.index(after: qi)...])
        }
        let cleaned = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let base = activeBase.absoluteString
        let urlStr = query.isEmpty ? (base + "/" + cleaned) : (base + "/" + cleaned + "?" + query)
        return URL(string: urlStr)
    }

    func coverCandidates(_ work: Work, covers: CoversMap, tier: CoverTier, side: CoverSide) -> [URL] {
        var out: [URL] = []
        let entry = covers[work.k]
        let meta = side == .landscape ? entry?.l : entry?.p
        let fallback = side == .landscape ? entry?.p : entry?.l

        func add(_ m: CoverMeta?, _ path: String) {
            let rel: String
            switch tier {
            case .quality: rel = (m?.u.isEmpty == false ? m!.u : path)
            case .saver:   rel = (m?.q.isEmpty == false ? m!.q : (m?.t.isEmpty == false ? m!.t : path))
            }
            if rel.isEmpty { return }
            let full = rel.hasPrefix("/wall-thumbs-big/") ? rel : "/wall-thumbs-big/" + rel
            if let u = absolute(full) { out.append(u) }
        }
        if let m = meta, !m.u.isEmpty || !m.q.isEmpty || !m.t.isEmpty {
            add(meta, "")
        }
        if side == .landscape, let m = fallback, !m.u.isEmpty || !m.q.isEmpty || !m.t.isEmpty {
            add(fallback, "")
        }
        let enc = work.k.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? work.k
        if work.big == 1, let u = absolute("/wall-thumbs-big/\(enc).webp") { out.append(u) }
        if work.th == 1, let u = absolute("/wall-thumbs/\(enc).webp") { out.append(u) }
        if !work.c.isEmpty, let u = absolute(work.c) { out.append(u) }
        if side == .portrait, let m = entry?.l {
            let rel = tier == .saver ? (m.q.isEmpty ? m.t : m.q) : m.u
            if !rel.isEmpty, let u = absolute("/wall-thumbs-big/" + rel) { out.append(u) }
        }
        var seen = Set<URL>()
        return out.filter { seen.insert($0).inserted } // 去重且保持优先级顺序
    }

    func actorAvatar(_ idx: Int, actor: Actor? = nil) -> URL? {
        if let av = actor?.av, !av.isEmpty { return absolute(av) }
        return absolute("/wall-avatars/\(idx).webp")
    }

    func shotURLs(_ detail: WorkDetail?, code: String) -> [URL] {
        var out: [URL] = []
        if let d = detail, !d.sh.isEmpty, let u = absolute(d.sh) { out.append(u) }
        let enc = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        if let d = detail {
            for f in d.lf {
                let fe = f.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? f
                if let u = absolute("/wall-fanart/\(enc)/\(fe)") { out.append(u) }
            }
        }
        return out
    }

    func streamURL(_ code: String, index: Int) -> URL? {
        let c = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        return absolute("/api/wall/stream/\(c)?i=\(index)")
    }

    /// 根据源格式选择播放地址：MP4/MOV 直走流代理；MKV/AVI/WMV 等走 NAS ffmpeg 实时转封装 HLS
    func playbackURL(_ code: String, source: PlaySource, ss: Int = 0) -> URL? {
        let ext = source.ext.lowercased()
        if ext == "mp4" || ext == "m4v" || ext == "mov" {
            return streamURL(code, index: source.id)
        }
        if let u = hlsURL(code: code, source: source, ss: ss) { return u }
        return streamURL(code, index: source.id)
    }

    /// NAS HLS 会话地址：ss>0 时会话从第 ss 秒开始生成（用于任意位置跳转 / 续播），路径带 ss 以便分段请求沿用同一会话
    func hlsURL(code: String, source: PlaySource, ss: Int = 0) -> URL? {
        let key = ShotLoader.normCode(code) + "_\(source.id)"
        if ss >= 2 {
            return absolute("/api/wall/hls/\(key)/\(ss)/index.m3u8")
        }
        return absolute("/api/wall/hls/\(key)/index.m3u8")
    }

    /// 时长探测：NAS ffprobe 读容器头并缓存（/api/wall/duration/:key），返回秒数
    func probeDuration(code: String, source: PlaySource) async -> Double? {
        let key = ShotLoader.normCode(code) + "_\(source.id)"
        guard let u = absolute("/api/wall/duration/\(key)") else { return nil }
        var req = URLRequest(url: u)
        req.timeoutInterval = 25
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        struct DurResp: Decodable {
            let ok: Bool
            let duration: Double?
        }
        guard let r = try? JSONDecoder().decode(DurResp.self, from: data), r.ok,
              let d = r.duration, d > 1 else { return nil }
        return d
    }

    /// 字幕 VTT 地址（play.json 中路径相对 /wall-data/）
    func subtitleURL(_ path: String) -> URL? {
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return URL(string: path) }
        let cleaned = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return absolute("/wall-data/" + cleaned)
    }

    func trailer(_ code: String) async throws -> TrailerResponse {
        let c = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        return try await request("/api/wall/trailer/\(c)")
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        return indices.contains(index) ? self[index] : nil
    }
}
