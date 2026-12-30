import SwiftUI
import UIKit

struct WallGridView: View {
    @EnvironmentObject var store: WallStore
    @EnvironmentObject var chrome: ChromeState
    @ObservedObject private var prefs = WallPrefs.shared
    @State private var filters = WallFilters()
    @State private var shown = 36
    @State private var showFilters = false
    @State private var showLayout = false
    @State private var showAccount = false
    @State private var navPath = NavigationPath()

    private var list: [Work] { store.filtered(filters) }

    var body: some View {
        NavigationStack(path: $navPath) {
            mainContent
                .navigationTitle("海报墙")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $filters.query, prompt: "番号 / 演员 / 片商 / 标题")
                .onChange(of: filters) { _, _ in shown = 36 }
                .onChange(of: prefs.coverMode) { _, _ in shown = 36 }
                .toolbar { wallToolbar }
                .navigationDestination(for: Work.self) { w in
                    DetailView(work: w)
                }
                .sheet(isPresented: $showFilters) { FilterSheet(filters: $filters).environmentObject(store) }
                .sheet(isPresented: $showLayout) { LayoutSheet() }
                .sheet(isPresented: $showAccount) { AccountSheet().environmentObject(store) }
                .refreshable { await store.load(force: true) }
                .task { await store.load() }
        }
    }

    private var mainContent: some View {
        Group {
            if store.isLoading && store.works.isEmpty {
                loadingView
            } else if let err = store.errorMessage, store.works.isEmpty {
                errorView(err)
            } else {
                wallGrid
            }
        }
        .background(
            LinearGradient(
                colors: [Color.pink.opacity(0.10), Color.purple.opacity(0.06), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text(store.loadingText).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func errorView(_ err: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 44)).foregroundStyle(.orange)
            Text("连接失败").font(.headline)
            Text(err).font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
            Button("重试") { Task { await store.load(force: true) } }
                .buttonStyle(.borderedProminent).tint(.pink)
        }
    }

    private var wallGrid: some View {
        ScrollView {
            if let err = store.errorMessage, !store.works.isEmpty {
                errorBanner(err)
            }
            LazyVGrid(columns: prefs.gridColumns, spacing: 12) {
                ForEach(Array(list.prefix(shown)), id: \.k) { w in
                    cardRow(w)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 24)
            if shown < list.count {
                HStack {
                    Spacer()
                    ProgressView()
                    Text("加载中 \(shown)/\(list.count)").font(.caption)
                    Spacer()
                }
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            geo.contentOffset.y
        } action: { oldValue, newValue in
            handleScroll(oldValue, newValue)
        }
        .contentMargins(.bottom, 100, for: .scrollContent)
    }

    private func errorBanner(_ err: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("联网失败，请检查网络通道").font(.caption.weight(.semibold))
                Text("\(err) · 可在底部「设置」切换通道").font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("重试") { Task { await store.load(force: true) } }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.pink)
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private func handleScroll(_ oldValue: CGFloat, _ newValue: CGFloat) {
        if newValue > oldValue + 4 && newValue > 40 {
            if !chrome.hideTabBar { chrome.hideTabBar = true }
        } else if newValue < oldValue - 4 || newValue <= 20 {
            if chrome.hideTabBar { chrome.hideTabBar = false }
        }
    }

    private func cardRow(_ w: Work) -> some View {
        card(w)
            .onAppear { loadMoreIfNeeded(w) }
    }

    private func loadMoreIfNeeded(_ w: Work) {
        if let idx = list.firstIndex(where: { $0.k == w.k }), idx >= shown - 8 {
            shown = min(shown + 36, list.count)
        }
    }

    @ToolbarContentBuilder
    private var wallToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 14) {
                Button { showAccount = true } label: {
                    Image(systemName: store.user == nil ? "person.crop.circle" : "person.crop.circle.fill")
                        .foregroundStyle(store.user == nil ? Color.secondary : Color.pink)
                }
                Button { showLayout = true } label: {
                    Image(systemName: "rectangle.grid.2x2")
                }
                Button { showFilters = true } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .foregroundStyle(filters.hasActiveFilters ? .pink : .primary)
                }
            }
        }
    }

    private func card(_ w: Work) -> some View {
        NavigationLink(value: w) {
            cardBody(w)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { store.toggleFav(w.k) } label: {
                Label(store.fav.contains(w.k) ? "取消收藏" : "收藏",
                      systemImage: store.fav.contains(w.k) ? "heart.slash" : "heart")
            }
            Button { UIPasteboard.general.string = w.k } label: {
                Label("复制番号", systemImage: "doc.on.doc")
            }
            if let link = URL(string: "https://www.javbus.com/" + w.k) {
                Link("JavBus 查看", destination: link)
            }
        }
    }

    private func cardBody(_ w: Work) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverImage(urls: coverURLs(w))
                .aspectRatio(prefs.cardRatio, contentMode: .fit)
                .overlay(alignment: .topLeading) { codeBadge(w.k) }
                .overlay(alignment: .topTrailing) { resBadge(w.r) }
                .overlay(alignment: .bottomTrailing) { favBadge(w.k) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow)
                    Text(String(format: "%.2f", w.s)).font(.system(size: 10, weight: .semibold))
                    Spacer()
                    Text(w.n > 0 ? "\(w.n)人" : "").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                Text(w.title).font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.08), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
    }

    private func coverURLs(_ w: Work) -> [URL] {
        let side: CoverSide = prefs.coverMode == .landscape ? .landscape : .portrait
        return APIClient.shared.coverCandidates(w, covers: store.covers, tier: prefs.tier, side: side)
    }

    private func codeBadge(_ k: String) -> some View {
        Text(k)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.black.opacity(0.72), in: Capsule())
            .foregroundStyle(.white)
            .padding(5)
    }

    @ViewBuilder
    private func resBadge(_ r: String) -> some View {
        if !r.isEmpty {
            Text(r)
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(r == "4K" ? Color.pink : Color.black.opacity(0.72), in: Capsule())
                .foregroundStyle(.white)
                .padding(5)
        }
    }

    @ViewBuilder
    private func favBadge(_ k: String) -> some View {
        if store.fav.contains(k) {
            Image(systemName: "heart.fill").font(.caption)
                .foregroundStyle(.pink).padding(6)
        }
    }
}
