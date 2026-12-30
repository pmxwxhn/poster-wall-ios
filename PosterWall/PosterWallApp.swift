import SwiftUI
import UIKit
import LocalAuthentication

@main
struct PosterWallApp: App {
    @StateObject private var store = WallStore.shared
    @State private var unlocked = false

    var body: some Scene {
        WindowGroup {
            Group {
                if UserDefaults.standard.bool(forKey: "pw.faceid") && !unlocked {
                    lockView
                } else {
                    WallGridView()
                        .environmentObject(store)
                }
            }
            .preferredColorScheme(.dark)
            .task {
                if !UserDefaults.standard.bool(forKey: "pw.faceid") { unlocked = true }
                await store.load()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                if UserDefaults.standard.bool(forKey: "pw.faceid") { unlocked = false }
            }
        }
    }

    private var lockView: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill").font(.system(size: 56)).foregroundStyle(.pink)
            Text("海报墙已锁定").font(.title3.weight(.semibold))
            Button("使用 Face ID 解锁") { unlock() }
                .buttonStyle(.borderedProminent).tint(.pink)
        }
        .task { unlock() }
    }

    private func unlock() {
        let ctx = LAContext()
        ctx.localizedReason = "解锁海报墙"
        var err: NSError?
        if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁海报墙") { ok, _ in
                Task { @MainActor in unlocked = ok }
            }
        } else {
            Task { @MainActor in unlocked = true }
        }
    }
}
