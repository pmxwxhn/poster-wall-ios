import SwiftUI

/// 底部悬浮玻璃标签栏：自绘 Liquid Glass 风格（超薄材质 + 高光描边 + 胶囊选中态），
/// 四个页面用 ZStack 保活以保留滚动位置与导航栈状态。
struct TabItem: Identifiable {
    let id: Int
    let title: String
    let icon: String
}

struct MainTabView: View {
    @EnvironmentObject var store: WallStore
    @ObservedObject private var theme = ThemeManager.shared
    @State private var tab = 0

    private let items: [TabItem] = [
        TabItem(id: 0, title: "海报墙", icon: "square.grid.2x2.fill"),
        TabItem(id: 1, title: "演员", icon: "person.2.fill"),
        TabItem(id: 2, title: "收藏", icon: "heart.fill"),
        TabItem(id: 3, title: "设置", icon: "gearshape.fill")
    ]

    var body: some View {
        ZStack {
            WallGridView()
                .opacity(tab == 0 ? 1 : 0)
                .allowsHitTesting(tab == 0)
            ActorsView()
                .opacity(tab == 1 ? 1 : 0)
                .allowsHitTesting(tab == 1)
            FavoritesView()
                .opacity(tab == 2 ? 1 : 0)
                .allowsHitTesting(tab == 2)
            SettingsView(isSheet: false)
                .opacity(tab == 3 ? 1 : 0)
                .allowsHitTesting(tab == 3)
        }
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: 68)
        }
        .overlay(alignment: .bottom) {
            GlassTabBar(tab: $tab, items: items)
        }
        .background(background)
    }

    private var background: Color {
        if theme.effective == .dark && theme.deepGray {
            return theme.deepGrayBackground
        }
        return Color(.systemBackground)
    }
}

struct GlassTabBar: View {
    @Binding var tab: Int
    let items: [TabItem]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                tabButton(item)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(highlight, lineWidth: 1))
        .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.16), radius: 18, y: 8)
        .padding(.horizontal, 20)
        .padding(.bottom, 2)
    }

    private var highlight: LinearGradient {
        LinearGradient(
            colors: [.white.opacity(scheme == .dark ? 0.38 : 0.85), .white.opacity(0.04)],
            startPoint: .top,
            endPoint: .bottom
        )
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
            .padding(.vertical, 8)
            .foregroundStyle(selected ? Color.pink : unselectedColor)
            .background {
                if selected {
                    Capsule().fill(.pink.opacity(scheme == .dark ? 0.22 : 0.14))
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var unselectedColor: Color {
        scheme == .dark ? Color.white.opacity(0.62) : Color.black.opacity(0.55)
    }
}
