import SwiftUI
import UIKit

struct TabItem: Identifiable {
    let id: Int
    let title: String
    let icon: String
}

struct MainTabView: View {
    @EnvironmentObject var store: WallStore
    @ObservedObject private var theme = ThemeManager.shared
    @StateObject private var chrome = ChromeState()
    @ObservedObject private var prefs = WallPrefs.shared
    @State private var tab = 0

    private let items: [TabItem] = [
        TabItem(id: 0, title: "海报墙", icon: "square.grid.2x2.fill"),
        TabItem(id: 1, title: "演员", icon: "person.2.fill"),
        TabItem(id: 2, title: "收藏", icon: "heart.fill"),
        TabItem(id: 3, title: "设置", icon: "gearshape.fill")
    ]

    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                liquidTabView
            } else {
                customTabView
            }
        }
        .background(background)
        .overlay(alignment: .topTrailing) {
            if prefs.showFPS {
                FPSOverlay()
                    .padding(.top, 52)
                    .padding(.trailing, 12)
            }
        }
    }

    /// iOS 26+：系统原生 Liquid Glass 悬浮标签栏 + 下滑自动收起
    @available(iOS 26.0, *)
    private var liquidTabView: some View {
        TabView(selection: $tab) {
            Tab("海报墙", systemImage: "square.grid.2x2.fill", value: 0) {
                WallGridView()
            }
            Tab("演员", systemImage: "person.2.fill", value: 1) {
                ActorsView()
            }
            Tab("收藏", systemImage: "heart.fill", value: 2) {
                FavoritesView()
            }
            Tab("设置", systemImage: "gearshape.fill", value: 3) {
                SettingsView(isSheet: false)
            }
        }
        .tint(.pink)
        // 不要「收缩成按钮」的形态：下滑时在 WallGridView 里通过 .toolbar(.hidden, for: .tabBar) 整条隐藏
        .tabBarMinimizeBehavior(.never)
        .environmentObject(chrome)
        .onChange(of: tab) { _, _ in
            if chrome.hideTabBar { chrome.hideTabBar = false }
            if chrome.hideTopBar { chrome.hideTopBar = false }
        }
    }

    /// iOS 18–25：自绘玻璃底栏（内容延伸到屏幕底部，真实背景模糊）
    private var customTabView: some View {
        ZStack(alignment: .bottom) {
            WallGridView()
                .ignoresSafeArea(edges: .bottom)
                .opacity(tab == 0 ? 1 : 0)
                .allowsHitTesting(tab == 0)
            ActorsView()
                .ignoresSafeArea(edges: .bottom)
                .opacity(tab == 1 ? 1 : 0)
                .allowsHitTesting(tab == 1)
            FavoritesView()
                .ignoresSafeArea(edges: .bottom)
                .opacity(tab == 2 ? 1 : 0)
                .allowsHitTesting(tab == 2)
            SettingsView(isSheet: false)
                .ignoresSafeArea(edges: .bottom)
                .opacity(tab == 3 ? 1 : 0)
                .allowsHitTesting(tab == 3)
            glassBar
                .opacity(chrome.hideTabBar ? 0 : 1)
                .offset(y: chrome.hideTabBar ? 110 : 0)
                .animation(.easeInOut(duration: 0.22), value: chrome.hideTabBar)
                .animation(.spring(response: 0.32, dampingFraction: 0.8), value: tab)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .environmentObject(chrome)
    }

    private var glassBar: some View {
        GlassTabBar(tab: $tab, items: items)
    }

    private var background: Color {
        if theme.effective == .dark && theme.deepGray {
            return theme.deepGrayBackground
        }
        return Color(.systemBackground)
    }
}

/// 自绘 Liquid Glass 风格悬浮底栏：超薄毛玻璃 + 镜面高光 + 渐变描边 + 胶囊选中态
struct GlassTabBar: View {
    @Binding var tab: Int
    let items: [TabItem]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                tabButton(item)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            Capsule().fill(.ultraThinMaterial)
        }
        .overlay {
            Capsule().fill(
                LinearGradient(
                    colors: [
                        .white.opacity(scheme == .dark ? 0.16 : 0.55),
                        .white.opacity(0.02),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .allowsHitTesting(false)
        }
        .overlay {
            Capsule().strokeBorder(
                LinearGradient(
                    colors: [
                        .white.opacity(scheme == .dark ? 0.45 : 0.95),
                        .white.opacity(scheme == .dark ? 0.08 : 0.25)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 22, y: 10)
        .padding(.horizontal, 22)
        .padding(.bottom, 4)
    }

    private func tabButton(_ item: TabItem) -> some View {
        let selected = tab == item.id
        return Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                tab = item.id
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.icon)
                    .font(.system(size: 18, weight: .semibold))
                Text(item.title)
                    .font(.system(size: 10, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .foregroundStyle(selected ? Color.pink : unselectedColor)
            .background {
                if selected {
                    Capsule().fill(.pink.opacity(scheme == .dark ? 0.24 : 0.15))
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var unselectedColor: Color {
        scheme == .dark ? Color.white.opacity(0.62) : Color.black.opacity(0.55)
    }
}


// MARK: - 实时帧率监控（设置 → 播放 → 显示实时帧率）

final class FPSMonitor: NSObject, ObservableObject {
    @Published var fps: Int = 60
    private var link: CADisplayLink?
    private var count = 0
    private var last = CACurrentMediaTime()

    override init() {
        super.init()
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    deinit {
        link?.invalidate()
    }

    @objc private func tick() {
        count += 1
        let now = CACurrentMediaTime()
        if now - last >= 0.5 {
            fps = Int(round(Double(count) / (now - last)))
            count = 0
            last = now
        }
    }
}

struct FPSOverlay: View {
    @StateObject private var monitor = FPSMonitor()

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "speedometer")
                .font(.system(size: 9, weight: .bold))
            Text("\(monitor.fps) FPS")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(monitor.fps >= 55 ? Color.green : (monitor.fps >= 45 ? Color.yellow : Color.red))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
        .allowsHitTesting(false)
    }
}
