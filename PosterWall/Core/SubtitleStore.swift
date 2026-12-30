import Foundation
import Combine

struct SubtitleCue: Identifiable, Hashable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
}

/// 字幕加载与时间轴匹配（WebVTT，来自 NAS 本地字幕 /wall-data/subs/...）
final class SubtitleStore: ObservableObject {
    @Published private(set) var cues: [SubtitleCue] = []
    @Published private(set) var loading = false
    @Published private(set) var errorText = ""
    @Published private(set) var track: SubtitleTrack?

    private var loadedPath = ""

    func load(_ track: SubtitleTrack?) async {
        guard let t = track, let url = APIClient.shared.subtitleURL(t.path) else {
            cues = []
            self.track = nil
            loadedPath = ""
            errorText = ""
            loading = false
            return
        }
        if loadedPath == t.path && !cues.isEmpty {
            self.track = t
            errorText = ""
            return
        }
        self.track = t
        loadedPath = t.path
        loading = true
        errorText = ""
        do {
            var req = URLRequest(url: url)
            req.cachePolicy = .returnCacheDataElseLoad
            req.timeoutInterval = 15
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let txt = String(data: data, encoding: .utf8) else {
                throw NSError(domain: "Subtitle", code: code, userInfo: [NSLocalizedDescriptionKey: "字幕加载失败（HTTP \(code)）"])
            }
            cues = SubtitleParser.parse(txt)
            loading = false
        } catch {
            cues = []
            loading = false
            errorText = error.localizedDescription
        }
    }

    func clear() {
        cues = []
        track = nil
        loadedPath = ""
        errorText = ""
        loading = false
    }

    /// 返回当前时间对应的字幕文本
    func cue(at time: Double) -> String? {
        guard !cues.isEmpty, time >= 0 else { return nil }
        var lo = 0, hi = cues.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= time {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        guard found >= 0 else { return nil }
        let c = cues[found]
        if time <= c.end + 0.25 { return c.text }
        return nil
    }
}

enum SubtitleParser {
    static func parse(_ raw: String) -> [SubtitleCue] {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let blocks = text.components(separatedBy: "\n\n")
        var out: [SubtitleCue] = []
        var idx = 0
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = parseTime(parts[0]),
                  let end = parseTime(parts[1]),
                  end > start else { continue }
            var body = lines[(ti + 1)...].joined(separator: "\n")
            body = body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            body = body.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
            body = body
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty { continue }
            out.append(SubtitleCue(id: idx, start: start, end: end, text: body))
            idx += 1
        }
        return out.sorted { $0.start < $1.start }
    }

    private static func parseTime(_ raw: String) -> Double? {
        let token = raw.trimmingCharacters(in: .whitespaces)
            .components(separatedBy: .whitespaces).first ?? ""
        let parts = token.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard !parts.isEmpty else { return nil }
        var secs = 0.0
        for p in parts {
            guard let v = Double(p) else { return nil }
            secs = secs * 60 + v
        }
        return secs
    }
}
