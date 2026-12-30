import SwiftUI

enum CoverLayoutMode: String, CaseIterable, Identifiable {
    case portrait
    case landscape

    var id: String { rawValue }
    var label: String { self == .portrait ? "竖版海报" : "横版大图" }
}

/// 海报墙显示偏好：卡片样式（竖版/横版大图）、列数、图片质量、播放器行为
final class WallPrefs: ObservableObject {
    static let shared = WallPrefs()

    @Published var coverMode: CoverLayoutMode = .portrait { didSet { save() } }
    @Published var columns: Int = 0 { didSet { save() } }   // 0 = 自适应
    @Published var imageSaver: Bool = false { didSet { save() } }

    // 播放与调试
    @Published var autoLandscape: Bool = true { didSet { save() } }
    @Published var showFPS: Bool = false { didSet { save() } }

    private init() {
        let d = UserDefaults.standard
        coverMode = CoverLayoutMode(rawValue: d.string(forKey: "pw.layout.cover") ?? "") ?? .portrait
        columns = d.object(forKey: "pw.layout.cols") as? Int ?? 0
        imageSaver = d.bool(forKey: "pw.image.saver")
        autoLandscape = d.object(forKey: "pw.play.autolandscape") as? Bool ?? true
        showFPS = d.bool(forKey: "pw.debug.fps")
    }

    func save() {
        let d = UserDefaults.standard
        d.set(coverMode.rawValue, forKey: "pw.layout.cover")
        d.set(columns, forKey: "pw.layout.cols")
        d.set(imageSaver, forKey: "pw.image.saver")
        d.set(autoLandscape, forKey: "pw.play.autolandscape")
        d.set(showFPS, forKey: "pw.debug.fps")
    }

    var tier: CoverTier { imageSaver ? .saver : .quality }

    var gridColumns: [GridItem] {
        if coverMode == .landscape {
            return [GridItem(.adaptive(minimum: 160, maximum: 260), spacing: 10)]
        }
        if columns > 0 {
            return Array(repeating: GridItem(.flexible(), spacing: 10), count: columns)
        }
        return [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 10)]
    }

    /// 卡片宽高比：竖版 2:3，横版 1.484:1（与网页端大图模式一致）
    var cardRatio: CGFloat {
        coverMode == .landscape ? 1.484 : 2.0 / 3.0
    }
}

/// 底部栏显示状态（下滑隐藏 / 上滑显示）
final class ChromeState: ObservableObject {
    @Published var hideTabBar = false
    @Published var hideTopBar = false
}
