import SwiftUI

enum FilterKind: String, Hashable {
    case maker, director, series, actor, genre
}

struct FilterRoute: Hashable {
    let kind: FilterKind
    let value: String
    let actorIndex: Int?

    init(kind: FilterKind, value: String, actorIndex: Int? = nil) {
        self.kind = kind
        self.value = value
        self.actorIndex = actorIndex
    }
}

/// 详情页点击片商 / 导演 / 系列 / 题材 / 演员后进入的相关影片列表
struct FilterResultsView: View {
    @EnvironmentObject var store: WallStore
    @State private var list: [Work] = []
    @State private var shown = 60
    @State private var loading = true

    let route: FilterRoute

    private var title: String {
        switch route.kind {
        case .maker: return "片商 · \(route.value)"
        case .director: return "导演 · \(route.value)"
        case .series: return "系列 · \(route.value)"
        case .actor: return route.value
        case .genre: return "#\(route.value)"
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if loading {
                    ProgressView().padding(.top, 60)
                } else if list.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "film.stack").font(.title2).foregroundStyle(.secondary)
                        Text("暂无相关影片").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.top, 80)
                } else {
                    HStack {
                        Text("共 \(list.count) 部").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 10)], spacing: 12) {
                        ForEach(Array(list.prefix(shown).enumerated()), id: \.offset) { idx, w in
                            NavigationLink {
                                DetailView(work: w)
                            } label: {
                                WorkCardView(work: w)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if idx >= shown - 12 && shown < list.count { shown += 60 }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    if shown < list.count {
                        Button("加载更多（\(shown)/\(list.count)）") { shown += 60 }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.pink)
                    }
                }
            }
            .padding(.bottom, 30)
        }
        .background(
            LinearGradient(
                colors: [Color.pink.opacity(0.09), Color.purple.opacity(0.06), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
        .refreshable {
            await store.load(force: true)
            compute()
        }
        .contentMargins(.bottom, 90, for: .scrollContent)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: route) {
            if route.kind == .director || route.kind == .series {
                await store.loadDetail()
            }
            compute()
        }
    }

    private func compute() {
        var f = WallFilters()
        switch route.kind {
        case .maker:
            f.maker = route.value
        case .director:
            f.director = route.value
        case .series:
            f.series = route.value
        case .actor:
            if let idx = route.actorIndex {
                f.actor = idx
            } else {
                f.query = route.value
            }
        case .genre:
            f.genre = route.value
        }
        f.sort = .votes
        list = store.filtered(f)
        loading = false
    }
}
