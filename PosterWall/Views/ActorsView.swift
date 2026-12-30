import SwiftUI
import UIKit

struct ActorItem: Identifiable {
    let idx: Int
    let actor: Actor
    var id: String { actor.n }
}

/// 公共作品卡片（演员页 / 收藏页复用）
struct WorkCardView: View {
    @EnvironmentObject var store: WallStore
    let work: Work

    private var coverURLs: [URL] {
        let tier: CoverTier = WallPrefs.shared.tier
        return APIClient.shared.coverCandidates(work, covers: store.covers, tier: tier, side: .portrait)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverImage(urls: coverURLs)
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 4) {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow)
                Text(String(format: "%.2f", work.s)).font(.system(size: 10, weight: .semibold))
                Spacer()
                if !work.r.isEmpty {
                    Text(work.r).font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 2).padding(.top, 4)
            Text(work.title).font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
        }
    }
}

struct ActorsView: View {
    @EnvironmentObject var store: WallStore
    @State private var query = ""

    private var list: [ActorItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out: [ActorItem] = []
        for (i, a) in store.actors.enumerated() {
            if !q.isEmpty && !a.n.lowercased().contains(q) { continue }
            out.append(ActorItem(idx: i, actor: a))
            if out.count >= 300 { break }
        }
        return out
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 140), spacing: 12)], spacing: 16) {
                    ForEach(list) { item in
                        NavigationLink {
                            ActorWorksView(actorIndex: item.idx, actorName: item.actor.n)
                        } label: {
                            actorCard(item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 24)
            }
            .navigationTitle("演员")
            .searchable(text: $query, prompt: "搜索演员")
            .contentMargins(.bottom, 100, for: .scrollContent)
        }
    }

    private func actorCard(_ item: ActorItem) -> some View {
        VStack(spacing: 6) {
            CoverImage(urls: avatarURLs(item))
                .aspectRatio(1, contentMode: .fit)
                .frame(width: 88, height: 88)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white.opacity(0.08), lineWidth: 1))
            Text(item.actor.n).font(.caption).lineLimit(1)
            Text("\(item.actor.c) 部").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func avatarURLs(_ item: ActorItem) -> [URL] {
        var out: [URL] = []
        if let u = APIClient.shared.actorAvatar(item.idx, actor: item.actor) { out.append(u) }
        if let u = APIClient.shared.actorAvatar(item.idx) { out.append(u) }
        return out
    }
}

struct ActorWorksView: View {
    @EnvironmentObject var store: WallStore
    let actorIndex: Int
    let actorName: String

    private var list: [Work] {
        var f = WallFilters()
        f.actor = actorIndex
        f.sort = .votes
        return store.filtered(f)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 10)], spacing: 12) {
                ForEach(list) { w in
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
        .navigationTitle(actorName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
