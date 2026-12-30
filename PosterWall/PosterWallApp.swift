import SwiftUI
import Combine
import UIKit
import LocalAuthentication

/// 全局屏幕方向白名单：主界面固定竖屏，进入全屏播放时临时放开横屏（由 PlayerOrientation 控制）
final class PosterWallAppDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = .portrait
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientationMask
    }
}

@main
struct PosterWallApp: App {
    @UIApplicationDelegateAdaptor(PosterWallAppDelegate.self) private var appDelegate
    @StateObject private var store = WallStore.shared
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var phase: SetupPhase = .probing
    @State private var candidates: [ProbeCandidate] = []
    @State private var connectedAddress = ""
    @State private var loginError = ""
    @State private var showSettings = false
    @State private var unlocked = !UserDefaults.standard.bool(forKey: "pw.faceid")
    @State private var privacyBlur = false

    var body: some Scene {
        WindowGroup {
            Group {
                if !unlocked {
                    lockView
                } else if phase == .ready {
                    MainTabView()
                        .environmentObject(store)
                } else {
                    OnboardingView(
                        phase: phase,
                        candidates: candidates,
                        connectedAddress: connectedAddress,
                        loginError: loginError,
                        onRetry: { Task { await bootstrap() } },
                        onLogin: { u, p in Task { await handleLogin(u, p) } },
                        onOpenSettings: { showSettings = true }
                    )
                }
            }
            .preferredColorScheme(theme.preferred)
            .blur(radius: privacyBlur ? 24 : 0)
            .overlay {
                if privacyBlur {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                        VStack(spacing: 12) {
                            Image(systemName: "play.tv.fill")
                                .font(.system(size: 44, weight: .semibold))
                                .foregroundStyle(.pink)
                            Text("影视中心")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .ignoresSafeArea()
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(isSheet: true)
                    .environmentObject(store)
            }
            .task { await bootstrap() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                privacyBlur = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                privacyBlur = false
            }
            .onChange(of: scenePhase) { _, p in
                // 仅在真正进入后台时上锁，避免 Face ID 弹窗触发 willResignActive 导致反复锁定
                if p == .background, UserDefaults.standard.bool(forKey: "pw.faceid") {
                    unlocked = false
                }
            }
        }
    }

    private var lockView: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill").font(.system(size: 56)).foregroundStyle(.pink)
            Text("影视中心已锁定").font(.title3.weight(.semibold))
            Button("使用 Face ID 解锁") { unlock() }
                .buttonStyle(.borderedProminent).tint(.pink)
        }
        .task { unlock() }
    }

    private func unlock() {
        let ctx = LAContext()
        ctx.localizedReason = "解锁影视中心"
        ctx.localizedFallbackTitle = ""
        var err: NSError?
        if ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "解锁影视中心") { ok, _ in
                Task { @MainActor in unlocked = ok }
            }
        } else if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁影视中心") { ok, _ in
                Task { @MainActor in unlocked = ok }
            }
        } else {
            Task { @MainActor in unlocked = true }
        }
    }

    // MARK: - 自动网络筛查 -> 站点连通 -> 登录 -> 主页面

    private func bootstrap() async {
        let api = APIClient.shared
        loginError = ""

        // 快速路径：本地有缓存 → 直接进主页展示缓存（秒开），网络探测与刷新全部放后台
        if store.loadCached() {
            api.setStartupBase(api.lastGoodBase.isEmpty ? api.defaultLAN : api.lastGoodBase)
            phase = .ready
            Task { await store.load(force: false) }
            return
        }

        phase = .probing

        var raw: [(String, String, String)] = [
            ("lan", "局域网", api.defaultLAN),
            ("wan", "公网入口", api.wanAddress)
        ]
        if !api.customAddress.isEmpty {
            raw.append(("custom", "自定义地址", api.customAddress))
        }
        if !api.lastGoodBase.isEmpty && !raw.contains(where: { $0.2 == api.lastGoodBase }) {
            raw.append(("last", "上次成功", api.lastGoodBase))
        }
        var seen = Set<String>()
        let list = raw.filter { seen.insert($0.2).inserted }
            .map { ProbeCandidate(id: $0.0, label: $0.1, address: $0.2, state: .checking) }
        candidates = list

        let results = await withTaskGroup(of: (String, Bool).self) { group -> [(String, Bool)] in
            for c in list {
                group.addTask {
                    let url = URL(string: APIClient.normalize(c.address))!
                    let t: TimeInterval = (c.id == "lan") ? 1.6 : 5.0
                    return (c.id, await api.probe(url, timeout: t, attempts: 1))
                }
            }
            var out: [(String, Bool)] = []
            for await r in group { out.append(r) }
            return out
        }
        let okMap = Dictionary(uniqueKeysWithValues: results)
        candidates = list.map { c in
            var m = c
            m.state = (okMap[c.id] == true) ? .ok : .fail
            return m
        }

        let priority = ["lan", "last", "wan", "custom"]
        var chosen: ProbeCandidate?
        for id in priority {
            if let c = list.first(where: { $0.id == id && okMap[$0.id] == true }) {
                chosen = c
                break
            }
        }
        guard let chosen = chosen else {
            phase = .failed
            return
        }

        connectedAddress = chosen.address
        api.setStartupBase(chosen.address)

        // 已保存凭据则自动登录，直接进入主页面
        if api.hasSavedCredentials {
            let err = await store.signIn(api.savedUsername, api.savedPassword)
            if err == nil {
                await store.load()
                if store.errorMessage == nil {
                    phase = .ready
                    return
                }
                loginError = store.errorMessage ?? ""
            } else {
                loginError = err ?? ""
            }
        }
        phase = .login
    }

    private func handleLogin(_ username: String, _ password: String) async {
        loginError = ""
        let err = await store.signIn(username, password)
        if let e = err {
            loginError = e
            return
        }
        await store.load()
        if let e = store.errorMessage {
            loginError = e
            return
        }
        phase = .ready
    }
}
