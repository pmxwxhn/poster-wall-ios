import Foundation

// MARK: - 容错解码：NAS 静态数据存在 null / 数字与字符串混用，统一兜底，避免整份 JSON 解码失败

struct Manifest: Decodable {
    let v: Int
    let built: String
    let works: Int
    let actors: Int
    let withThumb: Int
    let withShot: Int

    enum CodingKeys: String, CodingKey {
        case v, built, works, actors
        case withThumb = "with_thumb"
        case withShot = "with_shot"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = (try? c.decode(Int.self, forKey: .v)) ?? 0
        built = (try? c.decode(String.self, forKey: .built)) ?? ""
        works = (try? c.decode(Int.self, forKey: .works)) ?? 0
        actors = (try? c.decode(Int.self, forKey: .actors)) ?? 0
        withThumb = (try? c.decode(Int.self, forKey: .withThumb)) ?? 0
        withShot = (try? c.decode(Int.self, forKey: .withShot)) ?? 0
    }
}

struct IndexResponse: Decodable { let works: [Work] }
struct ActorsResponse: Decodable { let actors: [Actor] }

struct Work: Decodable, Identifiable, Hashable {
    let k: String
    let t: String
    let s: Double
    let n: Int
    let d: String
    let m: String
    let a: [Int]
    let g: String
    let r: String
    let z: Double
    let st: String
    let x: Int
    let jd: String
    let vf: Int
    let ms: Int
    let ad: Int
    let adt: String
    let th: Int
    let sb: Int
    let c: String
    let big: Int

    var id: String { k }
    var title: String { t.isEmpty ? k : t }

    enum CodingKeys: String, CodingKey {
        case k, t, s, n, d, m, a, g, r, z, st, x, jd, vf, ms, ad, adt, th, sb, c, big
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        k = (try? c.decode(String.self, forKey: .k)) ?? ""
        t = (try? c.decode(String.self, forKey: .t)) ?? ""
        s = (try? c.decode(Double.self, forKey: .s)) ?? 0
        n = (try? c.decode(Int.self, forKey: .n)) ?? 0
        d = (try? c.decode(String.self, forKey: .d)) ?? ""
        m = (try? c.decode(String.self, forKey: .m)) ?? ""
        a = (try? c.decode([Int].self, forKey: .a)) ?? []
        g = (try? c.decode(String.self, forKey: .g)) ?? ""
        r = (try? c.decode(String.self, forKey: .r)) ?? ""
        z = (try? c.decode(Double.self, forKey: .z)) ?? 0
        st = (try? c.decode(String.self, forKey: .st)) ?? ""
        x = (try? c.decode(Int.self, forKey: .x)) ?? 0
        jd = (try? c.decode(String.self, forKey: .jd)) ?? ""
        vf = (try? c.decode(Int.self, forKey: .vf)) ?? 0
        ms = (try? c.decode(Int.self, forKey: .ms)) ?? 0
        ad = (try? c.decode(Int.self, forKey: .ad)) ?? 0
        adt = (try? c.decode(String.self, forKey: .adt)) ?? ""
        th = (try? c.decode(Int.self, forKey: .th)) ?? 0
        sb = (try? c.decode(Int.self, forKey: .sb)) ?? 0
        c = (try? c.decode(String.self, forKey: .c)) ?? ""
        big = (try? c.decode(Int.self, forKey: .big)) ?? 0
    }
}

struct Actor: Decodable, Identifiable, Hashable {
    let n: String
    let c: Int
    let s: Double
    let av: String
    let b: String
    let h: Int
    let ov: String

    var id: String { n }

    enum CodingKeys: String, CodingKey {
        case n, c, s, av, b, h, ov
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        n = (try? c.decode(String.self, forKey: .n)) ?? ""
        self.c = (try? c.decode(Int.self, forKey: .c)) ?? 0
        s = (try? c.decode(Double.self, forKey: .s)) ?? 0
        av = (try? c.decode(String.self, forKey: .av)) ?? ""
        b = (try? c.decode(String.self, forKey: .b)) ?? ""
        h = (try? c.decode(Int.self, forKey: .h)) ?? 0
        ov = (try? c.decode(String.self, forKey: .ov)) ?? ""
    }
}

struct CoverMeta: Decodable {
    let u: String
    let q: String
    let t: String
    let s: String
    let w: Int
    let h: Int
    let b: Int
    let qw: Int
    let qh: Int
    let tw: Int
    let th: Int

    enum CodingKeys: String, CodingKey {
        case u, q, t, s, w, h, b, qw, qh, tw, th
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        u = (try? c.decode(String.self, forKey: .u)) ?? ""
        q = (try? c.decode(String.self, forKey: .q)) ?? ""
        t = (try? c.decode(String.self, forKey: .t)) ?? ""
        s = (try? c.decode(String.self, forKey: .s)) ?? ""
        w = (try? c.decode(Int.self, forKey: .w)) ?? 0
        h = (try? c.decode(Int.self, forKey: .h)) ?? 0
        b = (try? c.decode(Int.self, forKey: .b)) ?? 0
        qw = (try? c.decode(Int.self, forKey: .qw)) ?? 0
        qh = (try? c.decode(Int.self, forKey: .qh)) ?? 0
        tw = (try? c.decode(Int.self, forKey: .tw)) ?? 0
        th = (try? c.decode(Int.self, forKey: .th)) ?? 0
    }
}

struct CoverEntry: Decodable {
    let p: CoverMeta?
    let l: CoverMeta?
}

typealias CoversMap = [String: CoverEntry]

// detail.json 的 vs 行是不定长数组，逐项转字符串
struct VersionRow: Decodable {
    let cells: [String]
    var model: String { cells.count > 0 ? cells[0] : "" }
    var res: String { cells.count > 1 ? cells[1] : "" }
    var version: String { cells.count > 2 ? cells[2] : "" }
    var size: String { cells.count > 3 ? cells[3] : "" }
    var ed2k: String { cells.count > 4 ? cells[4] : "" }
    var status: String { cells.count > 5 ? cells[5] : "" }
    var date: String { cells.count > 6 ? cells[6] : "" }
    var tgid: String { cells.count > 7 ? cells[7] : "" }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var arr: [String] = []
        while !c.isAtEnd && arr.count < 16 {
            if let s = try? c.decode(String.self) { arr.append(s) }
            else if let d = try? c.decode(Double.self) {
                arr.append(d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d))
            } else if let b = try? c.decode(Bool.self) { arr.append(b ? "1" : "0") }
            else { arr.append("") }
        }
        cells = arr
    }
}

struct WorkDetail: Decodable {
    let o: String
    let p: String
    let rt: String
    let a: [String]
    let vs: [VersionRow]
    let jd: String
    let sub: String
    let m: String
    let d: String
    let s: Double
    let n: Int
    let sh: String
    let lf: [String]
    let dir: String
    let ser: String

    enum CodingKeys: String, CodingKey {
        case o, p, rt, a, vs, jd, sub, m, d, s, n, sh, lf, dir, ser
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        o = (try? c.decode(String.self, forKey: .o)) ?? ""
        p = (try? c.decode(String.self, forKey: .p)) ?? ""
        rt = (try? c.decode(String.self, forKey: .rt)) ?? ""
        a = (try? c.decode([String].self, forKey: .a)) ?? []
        vs = (try? c.decode([VersionRow].self, forKey: .vs)) ?? []
        jd = (try? c.decode(String.self, forKey: .jd)) ?? ""
        sub = (try? c.decode(String.self, forKey: .sub)) ?? ""
        m = (try? c.decode(String.self, forKey: .m)) ?? ""
        d = (try? c.decode(String.self, forKey: .d)) ?? ""
        s = (try? c.decode(Double.self, forKey: .s)) ?? 0
        n = (try? c.decode(Int.self, forKey: .n)) ?? 0
        sh = (try? c.decode(String.self, forKey: .sh)) ?? ""
        lf = (try? c.decode([String].self, forKey: .lf)) ?? []
        dir = (try? c.decode(String.self, forKey: .dir)) ?? ""
        ser = (try? c.decode(String.self, forKey: .ser)) ?? ""
    }
}

typealias DetailMap = [String: WorkDetail]

// MARK: - 账号 / 收藏 / 片单

struct WallUser: Decodable {
    let id: String
    let name: String
    let username: String

    enum CodingKeys: String, CodingKey { case id, name, username }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        username = (try? c.decode(String.self, forKey: .username)) ?? ""
    }
}

struct Playlist: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let descr: String
    let cnt: Int
    let pub: Bool

    enum CodingKeys: String, CodingKey { case id, name, descr, cnt, pub }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        descr = (try? c.decode(String.self, forKey: .descr)) ?? ""
        cnt = (try? c.decode(Int.self, forKey: .cnt)) ?? 0
        pub = ((try? c.decode(Int.self, forKey: .pub)) ?? 0) != 0
    }
}

struct WallState: Decodable {
    let ok: Bool
    let user: WallUser?
    let fav: [String]
    let lists: [Playlist]

    enum CodingKeys: String, CodingKey { case ok, user, fav, lists }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        user = try? c.decode(WallUser.self, forKey: .user)
        fav = (try? c.decode([String].self, forKey: .fav)) ?? []
        lists = (try? c.decode([Playlist].self, forKey: .lists)) ?? []
    }
}

struct PlaylistDetail: Decodable {
    let ok: Bool
    let id: Int
    let name: String
    let descr: String
    let codes: [String]
    let mine: Bool

    enum CodingKeys: String, CodingKey { case ok, id, name, descr, codes, mine }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        descr = (try? c.decode(String.self, forKey: .descr)) ?? ""
        codes = (try? c.decode([String].self, forKey: .codes)) ?? []
        mine = (try? c.decode(Bool.self, forKey: .mine)) ?? false
    }
}

struct StatusResponse: Decodable {
    let ok: Bool
    let st: [String: String]
}

struct TrailerResponse: Decodable {
    let ok: Bool
    let code: String?
    let src: String?
}

struct OKResponse: Decodable {
    let ok: Bool
    let error: String?
}
