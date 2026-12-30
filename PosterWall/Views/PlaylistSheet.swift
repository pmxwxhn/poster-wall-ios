import SwiftUI

struct PlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: WallStore
    var targetCode: String? = nil

    @State private var newName = ""
    @State private var selected: Playlist?
    @State private var codes: [String] = []
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                if store.user == nil {
                    Section {
                        Text("请先在「设置」中登录账号，以同步收藏与片单。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } else {
                    if let code = targetCode {
                        Section("新建片单并加入 \(code)") {
                            HStack {
                                TextField("片单名称", text: $newName)
                                Button("创建") {
                                    let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !n.isEmpty else { return }
                                    Task {
                                        if await store.createPlaylist(name: n, code: code) {
                                            newName = ""
                                        }
                                    }
                                }
                                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                    Section("我的片单（\(store.playlists.count)）") {
                        ForEach(store.playlists) { p in
                            HStack {
                                NavigationLink(value: p) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.name)
                                        Text("\(p.cnt) 部\(p.pub ? " · 公开" : "")")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                if let code = targetCode {
                                    Button {
                                        Task {
                                            _ = await store.addToPlaylist(id: p.id, code: code)
                                            await store.refreshUserState()
                                        }
                                    } label: {
                                        Image(systemName: "plus.circle").foregroundStyle(.pink)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(targetCode == nil ? "片单" : "加入片单")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .navigationDestination(for: Playlist.self) { p in
                List {
                    ForEach(codes, id: \.self) { code in
                        if let w = store.works.first(where: { $0.k == code }) {
                            NavigationLink(value: w) {
                                Text("\(w.k)  \(w.title)").lineLimit(1)
                            }
                        } else {
                            Text(code)
                        }
                    }
                }
                .navigationTitle(p.name)
                .task {
                    loading = true
                    codes = await store.playlistCodes(p.id)
                    loading = false
                }
            }
            .navigationDestination(for: Work.self) { w in
                DetailView(work: w)
            }
            .overlay { if loading { ProgressView() } }
        }
    }
}
