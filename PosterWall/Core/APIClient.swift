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

final class APIClient {
    static let shared = APIClient()

    let defaultLAN = "http://192.168.31.49:8730"
    private let cfg = URLSessionConfiguration.default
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

    @discardableResult
    func resolve(force: Bool = false) async -> URL {
        if isResolving && !force { return activeBase }
        isResolving = true
        defer { isResolving = false }

        let m = mode
        var candidates: [URL] = []
        switch m {
        case .lan:
            candidates = [URL(string: Self.normalize(defaultLAN))!]
        case .wan:
            if let u = URL(string: Self.normalize(wanAddress)), !wanAddress.isEmpty { candidates = [u] }
        case .custom:
            if let u = URL(string: Self.normalize(customAddress)), !customAddress.isEmpty { candidates = [u] }
        case .auto:
            candidates.append(URL(string: Self.normalize(defaultLAN))!)
            if !wanAddress.isEmpty, let u = URL(string: Self.normalize(wanAddress)) { candidates.append(u) }
        }
        if candidates.isEmpty { candidates = [URL(string: Self.normalize(defaultLAN))!] }

        if candidates.count == 1 {
            activeBase = candidates[0]
            return activeBase
        }
        // 并发探测，保持候选顺序（局域网优先）
        let results = await withTaskGroup(of: (Int, Bool).self) { group -> [(Int, Bool)] in
            for (i, u) in candidates.enumerated() {
                group.addTask { (i, await self.probe(u)) }
            }
            var out: [(Int, Bool)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }
        if let first = results.first(where: { $0.1 }), let u = candidates[safe: first.0] {
            activeBase = u
            lastGoodBase = u.absoluteString
        } else {
            activeBase = candidates[0]
        }
        return activeBase
    }

    func probe(_ url: URL, timeout: TimeInterval = 1.0) async -> Bool {
        let u = url.appendingPathComponent("wall-data/manifest.json")
        var req = URLRequest(url: u)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (_, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            // 401/302/403 = 服务在线但需要口令登录，算探测成功
            return code == 200 || code == 302 || code == 401 || code == 403
        } catch {
            return false
        }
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
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 {
            if retryAuth, !savedUsername.isEmpty, !savedPassword.isEmpty {
                if try await login(savedUsername, savedPassword) {
                    return try await request(path, method: method, body: body, cache: cache, retryAuth: false)
                }
            }
            throw APIError.needAuth
        }
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw APIError.http(code, msg.isEmpty ? "请求失败" : String(msg.prefix(160)))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func login(_ username: String, _ password: String) async throws -> Bool {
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
