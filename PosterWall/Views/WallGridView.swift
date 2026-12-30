import SwiftUI
import UIKit

struct WallGridView: View {
    @EnvironmentObject var store: WallStore
    @State private var filters = WallFilters()
    @State private var shown = 36
    @State private var showFilters = false
    @State private var showSettings = false
    @State private var showPlaylists = false
    @State private var navPath = NavigationPath()

    private var list: [Work] { store.filtered(filters) }
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 10)]
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            mainContent
                .navigationTitle("海报墙")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $filters.query, prompt: "番号 / 演员 / 片商 / 标题")
                .onChange(of: filters) { _, _ in shown = 36 }
                .toolbar { wallToolbar }
                .navigationDestination(for: Work.self) { w in
                    DetailView(work: w)
                }
                .sheet(isPresented: $showFilters) { FilterSheet(filters: $filters) }
                .sheet(isPresented: $showSettings) { SettingsView() }
                .sheet(isPresented: $showPlaylists) { PlaylistSheet() }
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
    }

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text(store.loadingText).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func errorView(_ err: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 44)).foregroundStyle(.pink)
            Text("连接失败").font(.headline)
            Text(err).font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
            Button("重试") { Task { await store.load(force: true) } }
                .buttonStyle(.borderedProminent).tint(.pink)
        }
    }

    private var wallGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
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
        ToolbarItem(placement: .topBarLeading) {
            Button { showSettings = true } label: { Image(systemName: "gearshape") }
        }
        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 14) {
                Button { showPlaylists = true } label: { Image(systemName: "list.bullet.rectangle") }
                Button { filters.onlyFav.toggle() } label: {
                    Image(systemName: filters.onlyFav ? "heart.fill" : "heart")
                        .foregroundStyle(filters.onlyFav ? .pink : .primary)
                }
                Button { showFilters = true } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .foregroundStyle(filters.hasActiveFilters ? .pink : .primary)
                }
            }
        }
    }

    private func card(_ w: Work) -> some View {
        let tier: CoverTier = APIClient.shared.imageSaver ? .saver : .quality
        let urls = APIClient.shared.coverCandidates(w, covers: store.covers, tier: tier, side: .portrait)
        return NavigationLink(value: w) {
            cardBody(w, urls: urls)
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

    private func cardBody(_ w: Work, urls: [URL]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverImage(urls: urls)
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) { codeBadge(w.k) }
                .overlay(alignment: .topTrailing) { resBadge(w.r) }
                .overlay(alignment: .bottomTrailing) { favBadge(w.k) }
            HStack(spacing: 4) {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow)
                Text(String(format: "%.2f", w.s)).font(.system(size: 10, weight: .semibold))
                Spacer()
                Text(w.d.isEmpty ? "" : String(w.d.prefix(7)))
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2).padding(.top, 4)
            Text(w.title).font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
        }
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
