import SwiftUI

/// 底部 Tab 导航：iOS 18+ 使用系统 `Tab` API，在 iOS 26/27 上自动采用系统 Liquid Glass 玻璃材质底栏
struct MainTabView: View {
    @EnvironmentObject var store: WallStore
    @State private var tab = 0

    var body: some View {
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
        .toolbarBackground(.ultraThinMaterial, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}
