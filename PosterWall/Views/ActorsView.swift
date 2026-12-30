import SwiftUI
import UIKit

struct ActorItem: Identifiable {
    let idx: Int
    let actor: Actor
    var id: Int { idx }
}

/// 公共作品卡片（演员页 / 收藏页复用，与海报墙卡片同风格）
struct WorkCardView: View {
    @EnvironmentObject var store: WallStore
    let work: Work

    private var coverURLs: [URL] {
        let tier: CoverTier = WallPrefs.shared.tier
        return APIClient.shared.coverCandidates(work, covers: store.covers, tier: tier, side: .portrait)
    }

    var body: some View {
        WallCardBody(
            work: work,
            urls: coverURLs,
            ratio: 2.0 / 3.0,
            isLandscape: false,
            maxPixel: 460,
            isFav: store.fav.contains(work.k)
        )
    }
}

struct ActorsView: View {
    @EnvironmentObject var store: WallStore
    @State private var query = ""
    @State private var sort: ActorSort = .count
    @State private var limit = 120

    private var filtered: [(idx: Int, actor: Actor)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var arr: [(idx: Int, actor: Actor)] = []
        arr.reserveCapacity(store.actors.count)
        for (i, a) in store.actors.enumerated() {
            if !q.isEmpty && !a.n.lowercased().contains(q) { continue }
            arr.append((i, a))
        }
        switch sort {
        case .count: arr.sort { $0.actor.c != $1.actor.c ? $0.actor.c > $1.actor.c : $0.actor.n < $1.actor.n }
        case .rating: arr.sort { $0.actor.s != $1.actor.s ? $0.actor.s > $1.actor.s : $0.actor.c > $1.actor.c }
        case .name: arr.sort { $0.actor.n < $1.actor.n }
        }
        return arr
    }

    private var visible: [(idx: Int, actor: Actor)] {
        Array(filtered.prefix(limit))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    sortBar
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 140), spacing: 12)], spacing: 16) {
                        ForEach(Array(visible.enumerated()), id: \.offset) { pos, item in
                            NavigationLink {
                                ActorWorksView(actorIndex: item.idx, actorName: item.actor.n)
                            } label: {
                                actorCard(item.idx, item.actor)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if pos >= limit - 12 && limit < filtered.count { limit += 120 }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    if visible.count < filtered.count {
                        Button("加载更多（\(visible.count)/\(filtered.count)）") {
                            limit += 120
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.pink)
                        .padding(.vertical, 10)
                    } else if !filtered.isEmpty {
                        Text("共 \(filtered.count) 位演员")
                            .font(.caption2).foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    }
                }
                .padding(.bottom, 28)
            }
            .background(
                LinearGradient(
                    colors: [Color.pink.opacity(0.10), Color.purple.opacity(0.06), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ).ignoresSafeArea()
            )
            .navigationTitle("演员")
            .searchable(text: $query, prompt: "搜索演员")
            .onChange(of: query) { _, _ in limit = 120 }
            .contentMargins(.bottom, 100, for: .scrollContent)
        }
    }

    private var sortBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ActorSort.allCases) { s in
                    let on = sort == s
                    Button {
                        sort = s
                        limit = 120
                    } label: {
                        Text(s == .count ? "作品最多" : (s == .rating ? "评分最高" : "按姓名"))
                            .font(.caption.weight(on ? .semibold : .regular))
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(on ? Color.pink : Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                Text("共 \(store.actors.count) 位")
                    .font(.caption2).foregroundStyle(.secondary)
                    .padding(.trailing, 4)
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
        }
    }

    private func actorCard(_ idx: Int, _ a: Actor) -> some View {
        VStack(spacing: 6) {
            ZStack {
                if a.av.isEmpty {
                    Circle().fill(placeholderGradient(idx))
                    Text(String(a.n.prefix(1)))
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                } else {
                    CoverImage(urls: avatarURLs(idx, a), maxPixel: 160)
                }
            }
            .frame(width: 88, height: 88)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1))
            Text(a.n)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            HStack(spacing: 3) {
                Text("\(a.c) 部").font(.caption2).foregroundStyle(.secondary)
                Text("·").font(.caption2).foregroundStyle(.secondary)
                Image(systemName: "star.fill").font(.system(size: 7)).foregroundStyle(.yellow)
                Text(String(format: "%.2f", a.s)).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            if !a.ov.isEmpty {
                Text(a.ov)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func placeholderGradient(_ idx: Int) -> LinearGradient {
        let h1 = Double((idx * 47) % 360) / 360.0
        let h2 = Double((idx * 47 + 40) % 360) / 360.0
        return LinearGradient(
            colors: [
                Color(hue: h1, saturation: 0.55, brightness: 0.45),
                Color(hue: h2, saturation: 0.50, brightness: 0.32)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func avatarURLs(_ idx: Int, _ a: Actor) -> [URL] {
        var out: [URL] = []
        if let u = APIClient.shared.actorAvatar(idx, actor: a) { out.append(u) }
        if let u = APIClient.shared.actorAvatar(idx) { out.append(u) }
        return out
    }
}

struct ActorWorksView: View {
    @EnvironmentObject var store: WallStore
    let actorIndex: Int
    let actorName: String

    @State private var sort: SortMode = .votes
    @State private var list: [Work] = []
    @State private var shown = 48

    private let sorts: [SortMode] = [.votes, .score, .date, .new]

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(sorts) { s in
                                let on = sort == s
                                Button {
                                    sort = s
                                } label: {
                                    Text(s.label)
                                        .font(.caption.weight(on ? .semibold : .regular))
                                        .foregroundStyle(on ? Color.white : Color.primary)
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(Capsule().fill(on ? Color.pink : Color.white.opacity(0.10)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.leading, 14)
                    }
                    Text("\(list.count) 部")
                        .font(.caption2).foregroundStyle(.secondary)
                        .padding(.trailing, 14)
                }
                .padding(.top, 4)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 10)], spacing: 12) {
                    ForEach(Array(list.prefix(shown).enumerated()), id: \.offset) { pos, w in
                        NavigationLink {
                            DetailView(work: w)
                        } label: {
                            WorkCardView(work: w)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if pos >= shown - 10 && shown < list.count { shown += 48 }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 28)
            }
        }
        .background(
            LinearGradient(
                colors: [Color.pink.opacity(0.08), Color.purple.opacity(0.05), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ).ignoresSafeArea()
        )
        .contentMargins(.bottom, 100, for: .scrollContent)
        .navigationTitle(actorName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: sort) {
            var f = WallFilters()
            f.actor = actorIndex
            f.sort = sort
            list = store.filtered(f)
            shown = 48
        }
        .onAppear {
            if list.isEmpty {
                var f = WallFilters()
                f.actor = actorIndex
                f.sort = sort
                list = store.filtered(f)
            }
        }
    }
}
