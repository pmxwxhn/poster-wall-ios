import SwiftUI
import UIKit
import LocalAuthentication

@main
struct PosterWallApp: App {
    @StateObject private var store = WallStore.shared
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var phase: SetupPhase = .probing
    @State private var candidates: [ProbeCandidate] = []
    @State private var connectedAddress = ""
    @State private var loginError = ""
    @State private var showSettings = false
    @State private var unlocked = !UserDefaults.standard.bool(forKey: "pw.faceid")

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
            .sheet(isPresented: $showSettings) {
                SettingsView(isSheet: true)
                    .environmentObject(store)
            }
            .task { await bootstrap() }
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

        // 快速路径：有上次成功的通道且本地有缓存 → 直接进主页展示缓存，网络刷新放后台
        if !api.lastGoodBase.isEmpty, store.loadCached() {
            // 仅临时使用上次成功地址展示缓存，不改写用户选择的入口模式；后台 refresh 时会重新探测
            api.setStartupBase(api.lastGoodBase)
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
                    return (c.id, await api.probe(url, timeout: 1.6))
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
        // 按用户当前模式（默认自动：局域网优先、公网兜底）正式解析入口，不再强制写死自定义地址
        await api.resolve(force: true)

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
