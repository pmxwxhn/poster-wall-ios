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
    @State private var user = APIClient.shared.savedUsername
    @State private var pass = APIClient.shared.savedPassword
    @State private var saver = APIClient.shared.imageSaver
    @State private var faceID = UserDefaults.standard.bool(forKey: "pw.faceid")
    @State private var statusText = ""
    @State private var testing = false
    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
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
                    TextField("公网地址（隧道域名，域名会变时重新粘贴）", text: $wan)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .onChange(of: wan) { _, v in api.wanAddress = v }
                    Button("从剪贴板粘贴当前公网链接") {
                        if let raw = UIPasteboard.general.string,
                           let u = extractBase(raw) {
                            wan = u
                            api.wanAddress = u
                            statusText = "已填入 \(u)"
                        } else {
                            statusText = "剪贴板中没有有效的 http(s) 链接"
                        }
                    }
                    .font(.caption)
                    TextField("自定义地址", text: $custom)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .onChange(of: custom) { _, v in api.customAddress = v }
                    Button(testing ? "探测中…" : "测试连接并重新加载") {
                        testing = true
                        Task {
                            let u = await api.resolve(force: true)
                            let ok = await api.probe(u, timeout: 2.0)
                            statusText = ok ? "✓ 已连接 \(u.absoluteString)" : "✗ 无法连接 \(u.absoluteString)"
                            testing = false
                            if ok { await store.load(force: true) }
                        }
                    }
                    .disabled(testing)
                    if !statusText.isEmpty { Text(statusText).font(.caption).foregroundStyle(.secondary) }
                }

                Section("账号（公网需口令）") {
                    TextField("用户名", text: $user)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField("口令 / 密码", text: $pass)
                    HStack {
                        Button("登录") {
                            Task {
                                let err = await store.signIn(user, pass)
                                statusText = err ?? "✓ 登录成功：\(store.user?.name ?? store.user?.username ?? "访客")"
                            }
                        }
                        Spacer()
                        Button("退出", role: .destructive) {
                            Task { await store.signOut(); statusText = "已退出" }
                        }
                        .disabled(store.user == nil)
                    }
                    if let u = store.user {
                        Text("当前账号：\(u.name.isEmpty ? (u.username.isEmpty ? u.id : u.username) : u.name)").font(.caption)
                    }
                }

                Section("显示与隐私") {
                    Toggle("节省流量（低清封面）", isOn: $saver)
                        .onChange(of: saver) { _, v in api.imageSaver = v }
                    Toggle("启动时 Face ID 锁", isOn: $faceID)
                        .onChange(of: faceID) { _, v in UserDefaults.standard.set(v, forKey: "pw.faceid") }
                }

                Section("数据") {
                    HStack {
                        Text("作品 / 演员")
                        Spacer()
                        Text("\(store.works.count) / \(store.actors.count)").foregroundStyle(.secondary)
                    }
                    if let m = store.manifest {
                        HStack {
                            Text("数据版本")
                            Spacer()
                            Text("\(m.built) (v\(m.v))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("清除本地缓存并重新同步") {
                        store.clearCache()
                        store.detail = [:]
                        Task { await store.load(force: true) }
                    }
                    .foregroundStyle(.orange)
                }

                Section("关于") {
                    HStack {
                        Text("应用版本")
                        Spacer()
                        Text(appVersion).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("更新日志").font(.caption.weight(.semibold))
                        Text("V0.0.5 外观模式（系统/浅色/深色/定时/亮度）/ 自绘玻璃底栏 / 修复播放鉴权")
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
            .navigationTitle("设置")
            .toolbar {
                if isSheet {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }.fontWeight(.semibold)
                    }
                }
            }
        }
    }

    private var appearanceSection: some View {
        Section("外观") {
            Picker("外观模式", selection: $theme.mode) {
                ForEach(ThemeMode.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            if theme.mode == .time {
                DatePicker("深色开始时间", selection: timeBinding(isStart: true), displayedComponents: .hourAndMinute)
                DatePicker("深色结束时间", selection: timeBinding(isStart: false), displayedComponents: .hourAndMinute)
            }
            if theme.mode == .brightness {
                HStack(spacing: 10) {
                    Image(systemName: "moon.fill").foregroundStyle(.secondary)
                    Slider(value: $theme.brightnessThreshold, in: 0.05...0.8, step: 0.05)
                    Image(systemName: "sun.max.fill").foregroundStyle(.secondary)
                }
                Text("屏幕亮度低于 \(Int(theme.brightnessThreshold * 100))% 时自动进入深色模式")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Toggle("深色模式使用深灰配色", isOn: $theme.deepGray)
        }
    }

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

    private func extractBase(_ raw: String) -> String? {
        let pattern = "https?://[A-Za-z0-9.-]+(?::\\d+)?"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: raw, range: NSRange(location: 0, length: (raw as NSString).length)) else { return nil }
        return (raw as NSString).substring(with: m.range)
    }
}
