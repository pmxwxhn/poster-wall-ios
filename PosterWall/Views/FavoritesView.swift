import SwiftUI
import UIKit

struct FavoritesView: View {
    @EnvironmentObject var store: WallStore
    @State private var newListName = ""
    @State private var creating = false

    private var favWorks: [Work] {
        var f = WallFilters()
        f.onlyFav = true
        f.sort = .votes
        return store.filtered(f)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if store.user == nil {
                        loginHint
                    }
                    favoritesSection
                    playlistsSection
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 24)
            }
            .navigationTitle("收藏")
            .contentMargins(.bottom, 100, for: .scrollContent)
            .task { await store.refreshUserState() }
            .navigationDestination(for: Work.self) { w in
                DetailView(work: w)
            }
            .navigationDestination(for: Playlist.self) { p in
                PlaylistDetailView(playlist: p)
            }
        }
    }

    private var loginHint: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange)
            Text("登录账号后可同步收藏与片单，请在「设置」中登录")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的收藏").font(.headline)
                Spacer()
                Text("\(favWorks.count) 部").font(.caption).foregroundStyle(.secondary)
            }
            if favWorks.isEmpty {
                Text("还没有收藏，去海报墙点 ♥ 添加")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 10)], spacing: 12) {
                    ForEach(favWorks) { w in
                        NavigationLink(value: w) {
                            WorkCardView(work: w)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的片单").font(.headline)
                Spacer()
                Text("\(store.playlists.count) 个").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField("新建片单名称", text: $newListName)
                    .padding(10)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                Button(creating ? "创建中…" : "创建") {
                    let n = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !n.isEmpty else { return }
                    creating = true
                    Task {
                        _ = await store.createPlaylist(name: n)
                        newListName = ""
                        creating = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .disabled(creating || newListName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ForEach(store.playlists) { p in
                NavigationLink(value: p) {
                    HStack {
                        Image(systemName: "list.bullet.rectangle")
                            .foregroundStyle(.pink)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.subheadline)
                            Text("\(p.cnt) 部\(p.pub ? " · 公开" : "")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct PlaylistDetailView: View {
    @EnvironmentObject var store: WallStore
    let playlist: Playlist
    @State private var codes: [String] = []
    @State private var loading = true

    private var works: [Work] {
        codes.compactMap { code in store.works.first(where: { $0.k == code }) }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 10)], spacing: 12) {
                ForEach(works) { w in
                    NavigationLink {
                        DetailView(work: w)
                    } label: {
                        WorkCardView(work: w)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .contentMargins(.bottom, 100, for: .scrollContent)
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            loading = true
            codes = await store.playlistCodes(playlist.id)
            loading = false
        }
        .overlay {
            if loading { ProgressView() }
            else if works.isEmpty { Text("片单为空").font(.caption).foregroundStyle(.secondary) }
        }
    }
}
