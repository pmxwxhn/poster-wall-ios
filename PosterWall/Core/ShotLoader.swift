import UIKit

struct ShotSet {
    var movie: [UIImage] = []
    var official: [UIImage] = []
}

/// 预览截图加载：
/// - 影片预览截图：取 detail.sh 拼接长图，按 web 端规则（hdr=88*(W/1200)，2 列，帧高 fw*9/16）裁成单帧
/// - 官方预览截图：detail.lf 的本地 extrafanart 单图
enum ShotLoader {
    static func load(detail: WorkDetail?, code: String) async -> ShotSet {
        var set = ShotSet()
        guard let d = detail else { return set }
        async let movie = loadMovie(d)
        async let official = loadOfficial(d, code: code)
        set.movie = await movie
        set.official = await official
        return set
    }

    private static func loadMovie(_ d: WorkDetail) async -> [UIImage] {
        guard !d.sh.isEmpty, let u = APIClient.shared.absolute(d.sh) else { return [] }
        guard let img = await ImageCache.shared.image(for: u, maxPixel: 8000) else { return [] }
        return frames(from: img)
    }

    static func frames(from image: UIImage) -> [UIImage] {
        guard let cg = image.cgImage else { return [] }
        let W = CGFloat(cg.width)
        let H = CGFloat(cg.height)
        let hdr = 88 * (W / 1200)
        let fw = W / 2
        let fh = fw * 9 / 16
        guard fh > 0 else { return [] }
        let rows = Int(floor((H - hdr + 1) / fh))
        guard rows > 0 else { return [] }
        var out: [UIImage] = []
        out.reserveCapacity(rows * 2)
        for r in 0..<rows {
            for c in 0..<2 {
                let rect = CGRect(x: CGFloat(c) * fw, y: hdr + CGFloat(r) * fh, width: fw, height: fh)
                if let cropped = cg.cropping(to: rect) {
                    out.append(UIImage(cgImage: cropped, scale: 1, orientation: .up))
                }
            }
        }
        return out
    }

    private static func loadOfficial(_ d: WorkDetail, code: String) async -> [UIImage] {
        let files = d.lf
        guard !files.isEmpty else { return [] }
        let fk = normCode(code)
        let enc = fk.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fk
        let urls: [URL] = files.compactMap { f in
            let fe = f.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? f
            return APIClient.shared.absolute("/wall-fanart/\(enc)/\(fe)")
        }
        let results = await withTaskGroup(of: (Int, UIImage?).self) { group -> [(Int, UIImage?)] in
            for (i, u) in urls.enumerated() {
                group.addTask { (i, await ImageCache.shared.image(for: u, maxPixel: 1600)) }
            }
            var out: [(Int, UIImage?)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }
        return results.compactMap { $0.1 }
    }

    /// 与 web 端 norm() 一致：去非字母数字、转大写、数字去前导零（CAWD-992 → CAWD992，ABW-096 → ABW96）
    static func normCode(_ code: String) -> String {
        let s = code.uppercased().filter { $0.isLetter || $0.isNumber }
        guard let re = try? NSRegularExpression(pattern: "^(.*?)(\\d+)$") else { return s }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges == 3 else { return s }
        let prefix = ns.substring(with: m.range(at: 1))
        let digits = ns.substring(with: m.range(at: 2))
        return prefix + String(Int(digits) ?? 0)
    }
}
