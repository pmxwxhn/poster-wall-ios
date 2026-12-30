import Foundation
import SwiftUI

/// 播放记录（继续播放板块数据源，本地持久化）
struct PlaybackRecord: Codable, Identifiable, Hashable {
    let code: String
    var title: String
    var progress: Double
    var duration: Double
    var sourceIndex: Int
    var updatedAt: Double

    var id: String { code }

    var fraction: Double {
        guard duration > 1 else { return 0 }
        return min(1, max(0, progress / duration))
    }
}

final class PlaybackHistory: ObservableObject {
    static let shared = PlaybackHistory()

    @Published private(set) var items: [PlaybackRecord] = []
    private let key = "pw.playback.history"
    private var lastPersist: [String: Double] = [:]

    private init() { load() }

    func update(code: String, title: String, progress: Double, duration: Double, source: Int, force: Bool = false) {
        guard !code.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        let safeProgress = max(0, progress)
        if let idx = items.firstIndex(where: { $0.code == code }) {
            var rec = items.remove(at: idx)
            rec.title = title
            rec.progress = safeProgress
            if duration > 0 { rec.duration = duration }
            rec.sourceIndex = source
            rec.updatedAt = now
            items.insert(rec, at: 0)
        } else {
            items.insert(PlaybackRecord(code: code, title: title, progress: safeProgress, duration: duration, sourceIndex: source, updatedAt: now), at: 0)
        }
        if items.count > 30 { items.removeLast(items.count - 30) }
        let last = lastPersist[code] ?? 0
        if force || now - last > 3 {
            lastPersist[code] = now
            persist()
        }
    }

    /// 打开详情即记入最近观看（保留原进度并置顶），保证「继续观看」有内容
    func touch(code: String, title: String) {
        guard !code.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        if let idx = items.firstIndex(where: { $0.code == code }) {
            var rec = items.remove(at: idx)
            rec.title = title
            rec.updatedAt = now
            items.insert(rec, at: 0)
        } else {
            items.insert(PlaybackRecord(code: code, title: title, progress: 0, duration: 0, sourceIndex: 0, updatedAt: now), at: 0)
            if items.count > 30 { items.removeLast(items.count - 30) }
        }
        persist()
    }

    func record(for code: String) -> PlaybackRecord? {
        items.first { $0.code == code }
    }

    func remove(_ code: String) {
        items.removeAll { $0.code == code }
        persist()
    }

    func clear() {
        items = []
        persist()
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }

    private func load() {
        if let d = UserDefaults.standard.data(forKey: key),
           let arr = try? JSONDecoder().decode([PlaybackRecord].self, from: d) {
            items = arr
        }
    }
}
