import SwiftUI
import UIKit

enum ThemeMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark
    case time
    case brightness

    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        case .time: return "按时间自动切换"
        case .brightness: return "按屏幕亮度自动切换"
        }
    }
}

/// 外观管理：跟随系统 / 浅色 / 深色 / 定时区间 / 屏幕亮度阈值，支持深灰配色
final class ThemeManager: NSObject, ObservableObject {
    static let shared = ThemeManager()

    @Published var mode: ThemeMode = .system {
        didSet { save(); refresh() }
    }
    @Published var startHour: Int = 20 { didSet { save() } }
    @Published var startMinute: Int = 0 { didSet { save() } }
    @Published var endHour: Int = 6 { didSet { save() } }
    @Published var endMinute: Int = 0 { didSet { save() } }
    @Published var brightnessThreshold: Double = 0.2 {
        didSet { save(); refresh() }
    }
    @Published var deepGray: Bool = false {
        didSet { save() }
    }
    @Published private(set) var effective: ColorScheme = .dark

    private var timer: Timer?

    private override init() {
        super.init()
        let d = UserDefaults.standard
        mode = ThemeMode(rawValue: d.string(forKey: "pw.theme.mode") ?? "") ?? .system
        startHour = d.object(forKey: "pw.theme.sh") as? Int ?? 20
        startMinute = d.object(forKey: "pw.theme.sm") as? Int ?? 0
        endHour = d.object(forKey: "pw.theme.eh") as? Int ?? 6
        endMinute = d.object(forKey: "pw.theme.em") as? Int ?? 0
        brightnessThreshold = d.object(forKey: "pw.theme.bright") as? Double ?? 0.2
        deepGray = d.bool(forKey: "pw.theme.deepgray")
        refresh()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleChange),
            name: UIScreen.brightnessDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleChange),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    @objc private func handleChange() {
        refresh()
    }

    func refresh() {
        let systemDark = UIScreen.main.traitCollection.userInterfaceStyle == .dark
        switch mode {
        case .system:
            effective = systemDark ? .dark : .light
        case .light:
            effective = .light
        case .dark:
            effective = .dark
        case .time:
            let comps = Calendar.current.dateComponents([.hour, .minute], from: Date())
            let now = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
            let s = startHour * 60 + startMinute
            let e = endHour * 60 + endMinute
            let inRange: Bool
            if s <= e {
                inRange = now >= s && now < e
            } else {
                inRange = now >= s || now < e
            }
            effective = inRange ? .dark : .light
        case .brightness:
            effective = UIScreen.main.brightness < CGFloat(brightnessThreshold) ? .dark : .light
        }
    }

    /// 传给 SwiftUI `.preferredColorScheme`；返回 nil 表示完全跟随系统
    var preferred: ColorScheme? {
        if mode == .system { return nil }
        return effective
    }

    var deepGrayBackground: Color {
        Color(red: 0.11, green: 0.11, blue: 0.12)
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(mode.rawValue, forKey: "pw.theme.mode")
        d.set(startHour, forKey: "pw.theme.sh")
        d.set(startMinute, forKey: "pw.theme.sm")
        d.set(endHour, forKey: "pw.theme.eh")
        d.set(endMinute, forKey: "pw.theme.em")
        d.set(brightnessThreshold, forKey: "pw.theme.bright")
        d.set(deepGray, forKey: "pw.theme.deepgray")
    }
}
