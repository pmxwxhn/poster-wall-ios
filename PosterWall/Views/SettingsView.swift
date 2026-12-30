import SwiftUI
import UIKit

struct SettingsView: View {
    var isSheet: Bool = false
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: WallStore
    private let api = APIClient.shared

    @State private var mode: EndpointMode = APIClient.shared.mode
    @State private var wan = APIClient.shared.wanAddress
    @State private var custom = APIClient.shared.customAddress
    @State private var faceID = UserDefaults.standard.bool(forKey: "pw.faceid")
    @State private var statusText = ""
    @State private var testing = false
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var prefs = WallPrefs.shared

    var body: some View {
        NavigationStack {
            Form {
                headerSection
                playbackSection
                appearanceSection
                connectionSection
                privacySection
                dataSection
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(
                LinearGradient(
                    colors: [Color.pink.opacity(0.09), Color.purple.opacity(0.06), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ).ignoresSafeArea()
            )
            .navigationTitle("设置")
            .contentMargins(.bottom, 100, for: .scrollContent)
            .toolbar {
                if isSheet {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }.fontWeight(.semibold)
                    }
                }
            }
        }
    }

    // MARK: - 顶部信息卡

    private var headerSection: some View {
        Section {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.95, green: 0.30, blue: 0.58), Color(red: 0.45, green: 0.27, blue: 0.86)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 60, height: 60)
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("影视中心").font(.headline)
                    Text(appVersion).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.errorMessage == nil && !store.works.isEmpty ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(api.currentBaseString)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if let u = store.user {
                    VStack(alignment: .trailing, spacing: 2) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.pink)
                        Text(u.name.isEmpty ? (u.username.isEmpty ? u.id : u.username) : u.name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: 70, alignment: .trailing)
                    }
                } else {
                    Text("未登录")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - 播放

    private var playbackSection: some View {
        Section("播放") {
            Toggle("全屏自动横屏", isOn: $prefs.autoLandscape)
            Text("全屏播放时自动切换横屏，退出恢复竖屏。播放页支持双击播放/暂停、长按 2x 快进、左侧上下滑调亮度、右侧上下滑调音量、左右横滑拖动进度、画中画。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Toggle("显示实时帧率（调试）", isOn: $prefs.showFPS)
        }
    }

    // MARK: - 外观

    private var appearanceSection: some View {
        Section("外观") {
            HStack(spacing: 10) {
                ForEach(ThemeMode.allCases) { m in
                    Button {
                        theme.mode = m
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: themeIcon(m))
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 38, height: 38)
                                .background(
                                    Circle().fill(theme.mode == m ? Color.pink : Color(.tertiarySystemFill))
                                )
                                .foregroundStyle(theme.mode == m ? Color.white : Color.primary)
                            Text(themeShort(m))
                                .font(.system(size: 9))
                                .foregroundStyle(theme.mode == m ? Color.pink : Color.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
            if theme.mode == .time {
                DatePicker("深色开始", selection: timeBinding(isStart: true), displayedComponents: .hourAndMinute)
                DatePicker("深色结束", selection: timeBinding(isStart: false), displayedComponents: .hourAndMinute)
            }
            if theme.mode == .brightness {
                HStack(spacing: 10) {
                    Image(systemName: "moon.fill").foregroundStyle(.secondary)
                    Slider(value: $theme.brightnessThreshold, in: 0.05...0.8, step: 0.05)
                    Image(systemName: "sun.max.fill").foregroundStyle(.secondary)
                }
                Text("屏幕亮度低于 \(Int(theme.brightnessThreshold * 100))% 时自动进入深色模式")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Toggle("深色模式使用深灰配色", isOn: $theme.deepGray)
        }
    }

    private func themeIcon(_ m: ThemeMode) -> String {
        switch m {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .time: return "clock.fill"
        case .brightness: return "sun.min.fill"
        }
    }

    private func themeShort(_ m: ThemeMode) -> String {
        switch m {
        case .system: return "系统"
        case .light: return "浅色"
        case .dark: return "深色"
        case .time: return "定时"
        case .brightness: return "亮度"
        }
    }

    // MARK: - 连接

    private var connectionSection: some View {
        Section("连接入口") {
            Picker("模式", selection: $mode) {
                ForEach(EndpointMode.allCases) { Text($0.label).tag($0) }
            }
            .onChange(of: mode) { _, v in api.mode = v }
            HStack {
                Text("当前生效")
                Spacer()
                Text(api.currentBaseString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let m = store.manifest {
                HStack {
                    Text("数据版本")
                    Spacer()
                    Text("v\(m.v) · \(m.built)").font(.caption).foregroundStyle(.secondary)
                }
            }
            TextField("公网地址（隧道域名，域名会变时重新粘贴）", text: $wan)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onChange(of: wan) { _, v in api.wanAddress = v }
            Button {
                if let raw = UIPasteboard.general.string, let u = extractBase(raw) {
                    wan = u
                    api.wanAddress = u
                    statusText = "已填入 \(u)"
                } else {
                    statusText = "剪贴板中没有有效的 http(s) 链接"
                }
            } label: {
                Label("从剪贴板粘贴当前公网链接", systemImage: "doc.on.clipboard")
            }
            .font(.caption)
            TextField("自定义地址", text: $custom)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onChange(of: custom) { _, v in api.customAddress = v }
            Button {
                testing = true
                Task {
                    let u = await api.resolve(force: true)
                    let ok = await api.probe(u, timeout: 2.0)
                    statusText = ok ? "✓ 已连接 \(u.absoluteString)" : "✗ 无法连接 \(u.absoluteString)"
                    testing = false
                    if ok { await store.load(force: true) }
                }
            } label: {
                HStack {
                    if testing { ProgressView().scaleEffect(0.8) }
                    Text(testing ? "探测中…" : "测试连接并重新加载")
                }
            }
            .disabled(testing)
            if !statusText.isEmpty {
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 隐私

    private var privacySection: some View {
        Section("隐私") {
            Toggle("启动时 Face ID 锁", isOn: $faceID)
                .onChange(of: faceID) { _, v in UserDefaults.standard.set(v, forKey: "pw.faceid") }
            Text("账号登录 / 退出请在海报墙右上角头像按钮操作；封面布局与画质在同页右上角「显示设置」中调整。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 数据与缓存

    private var dataSection: some View {
        Section("数据与缓存") {
            HStack {
                Text("作品 / 演员")
                Spacer()
                Text("\(store.works.count) / \(store.actors.count)").foregroundStyle(.secondary)
            }
            HStack {
                Text("图片磁盘缓存")
                Spacer()
                Text(byteText(ImageCache.shared.diskUsage)).foregroundStyle(.secondary)
            }
            Button {
                store.clearCache()
                store.detail = [:]
                ImageCache.shared.clearAll()
                Task { await store.load(force: true) }
            } label: {
                Label("清除本地缓存并重新同步", systemImage: "trash")
            }
            .foregroundStyle(.orange)
            Button {
                PlaybackHistory.shared.clear()
            } label: {
                Label("清除继续播放记录", systemImage: "clock.arrow.circlepath")
            }
            .foregroundStyle(.orange)
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section("关于") {
            HStack {
                Text("应用版本")
                Spacer()
                Text(appVersion).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("更新日志").font(.caption.weight(.semibold))
                Text("V0.0.9 设备端 MKV 解码（VideoToolbox）不占 NAS / 继续观看 / 主页右上角玻璃按钮 / 详情点击筛选与2×2截图推荐 / 字幕加载与选择")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("V0.0.8 自定义播放器 / 截图双 Tab 与单图灯箱 / Face ID / 演员入口修复 / 卡片磨砂")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("V0.0.7 iOS 26 原生 Liquid Glass 底栏 / 修复版本号显示")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("V0.0.6 玻璃底栏下滑隐藏 / 右上角账号与显示设置 / 详情页重排与内联截图")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("V0.0.5 外观模式（系统/浅色/深色/定时/亮度）/ 修复播放鉴权")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("V0.0.4 底部玻璃标签栏 / 演员页 / 收藏页 / 默认按评分人数")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("V0.0.3 自动网络引导 / 新图标与名称「影视中心」/ 修复 404")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("V0.0.2 预置固定公网入口")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("V0.0.1 首个可用版本")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 辅助

    private func timeBinding(isStart: Bool) -> Binding<Date> {
        Binding<Date>(
            get: {
                var comps = DateComponents()
                comps.hour = isStart ? theme.startHour : theme.endHour
                comps.minute = isStart ? theme.startMinute : theme.endMinute
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                if isStart {
                    theme.startHour = c.hour ?? 20
                    theme.startMinute = c.minute ?? 0
                } else {
                    theme.endHour = c.hour ?? 6
                    theme.endMinute = c.minute ?? 0
                }
                theme.refresh()
            }
        )
    }

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "V\(short) (build \(build))"
    }

    private func byteText(_ bytes: Int) -> String {
        if bytes <= 0 { return "0 MB" }
        let mb = Double(bytes) / 1_048_576
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        return String(format: "%.1f MB", mb)
    }

    private func extractBase(_ raw: String) -> String? {
        let pattern = "https?://[A-Za-z0-9.-]+(?::\\d+)?"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: raw, range: NSRange(location: 0, length: (raw as NSString).length)) else { return nil }
        return (raw as NSString).substring(with: m.range)
    }
}
