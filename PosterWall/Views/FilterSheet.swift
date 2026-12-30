import SwiftUI
import UIKit

enum ActorSort: String, CaseIterable, Identifiable {
    case count = "作品数"
    case rating = "评分"
    case name = "姓名"
    var id: String { rawValue }
}

/// 筛选与排序面板：对齐 web 端筛选条件（年份 / 清晰度 / 版本 / 入库状态 / 片商 / 系列 / 女优），
/// 采用玻璃卡片 + 胶囊 chips 的移动端布局
struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: WallStore
    @Binding var filters: WallFilters

    @State private var actorQuery = ""
    @State private var actorSort: ActorSort = .count
    @State private var actorLimit = 40
    @State private var makerQuery = ""
    @State private var makerLimit = 40
    @State private var seriesQuery = ""
    @State private var seriesLimit = 40
    @State private var showActorPanel = true

    private var filteredActors: [ActorItem] {
        let q = actorQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var arr: [ActorItem] = []
        arr.reserveCapacity(store.actors.count)
        for (i, a) in store.actors.enumerated() {
            if !q.isEmpty && !a.n.lowercased().contains(q) { continue }
            arr.append(ActorItem(idx: i, actor: a))
        }
        switch actorSort {
        case .count: arr.sort { $0.actor.c != $1.actor.c ? $0.actor.c > $1.actor.c : $0.actor.n < $1.actor.n }
        case .rating: arr.sort { $0.actor.s != $1.actor.s ? $0.actor.s > $1.actor.s : $0.actor.c > $1.actor.c }
        case .name: arr.sort { $0.actor.n < $1.actor.n }
        }
        return arr
    }

    private var filteredMakers: [(String, Int)] {
        let q = makerQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.makers.filter { q.isEmpty || $0.0.lowercased().contains(q) }
    }

    private var filteredSeries: [(String, Int)] {
        let q = seriesQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.seriesList.filter { q.isEmpty || $0.0.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    sortCard
                    selectedSummary
                    yearCard
                    qualityCard
                    statusCard
                    actorCard
                    makerCard
                    seriesCard
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
            .background(
                LinearGradient(
                    colors: [Color.pink.opacity(0.10), Color.purple.opacity(0.06), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ).ignoresSafeArea()
            )
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("重置") {
                        let s = filters.sort
                        filters = WallFilters(sort: s)
                        actorQuery = ""; makerQuery = ""; seriesQuery = ""
                    }
                    .foregroundStyle(.pink)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.fontWeight(.semibold)
                }
            }
            .task { await store.loadDetail() }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: - 卡片容器

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground).opacity(0.94), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.08), lineWidth: 0.8))
    }

    private func chipsRow(_ items: [(label: String, value: String, count: Int?)], selected: String, onTap: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    let on = selected == item.value
                    Button { onTap(item.value) } label: {
                        HStack(spacing: 3) {
                            Text(item.label).font(.caption.weight(on ? .semibold : .regular))
                            if let c = item.count, c > 0 {
                                Text("\(c)").font(.caption2).opacity(0.65)
                            }
                        }
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(on ? Color.pink : Color(.tertiarySystemFill)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 排序

    private var sortCard: some View {
        card("排序") {
            let sortItems: [(label: String, value: String, count: Int?)] = SortMode.allCases.map { (label: $0.label, value: $0.rawValue, count: nil) }
            chipsRow(sortItems, selected: filters.sort.rawValue) { raw in
                if let m = SortMode(rawValue: raw) { filters.sort = m }
            }
            Button {
                filters.onlyFav.toggle()
            } label: {
                HStack {
                    Image(systemName: filters.onlyFav ? "heart.fill" : "heart")
                        .foregroundStyle(filters.onlyFav ? .pink : .secondary)
                    Text("仅看我的收藏").font(.subheadline)
                    Spacer()
                    if filters.onlyFav {
                        Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.pink)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 已选筛选

    @ViewBuilder
    private var selectedSummary: some View {
        let hasAny = filters.actor != nil || !filters.year.isEmpty || !filters.res.isEmpty || filters.ver != 0
            || !filters.st.isEmpty || !filters.maker.isEmpty || !filters.series.isEmpty
        if hasAny {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let ai = filters.actor, let a = store.actors[safe: ai] {
                        chip("女优：\(a.n)") { filters.actor = nil }
                    }
                    if !filters.year.isEmpty { chip("年份：\(filters.year)") { filters.year = "" } }
                    if !filters.res.isEmpty { chip("清晰度：\(filters.res)") { filters.res = "" } }
                    if filters.ver != 0 { chip("版本：\(filters.ver == 1 ? "无水印" : "普通")") { filters.ver = 0 } }
                    if !filters.st.isEmpty {
                        chip("状态：\(filters.st == "ok" ? "已入库" : (filters.st == "mid" ? "离线中" : "未离线"))") { filters.st = "" }
                    }
                    if !filters.maker.isEmpty { chip("片商：\(filters.maker)") { filters.maker = "" } }
                    if !filters.series.isEmpty { chip("系列：\(filters.series)") { filters.series = "" } }
                }
            }
        }
    }

    private func chip(_ text: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Text(text).font(.caption2).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Color.pink.opacity(0.16)))
        .foregroundStyle(.pink)
    }

    // MARK: - 年份 / 清晰度

    private var yearCard: some View {
        card("年份") {
            let years = store.years
            let items: [(label: String, value: String, count: Int?)] = [(label: "全部", value: "", count: nil)] + years.map { (label: $0, value: $0, count: nil) }
            chipsRow(items, selected: filters.year) { v in
                filters.year = v
            }
        }
    }

    private var qualityCard: some View {
        card("清晰度") {
            let resList = ["8K", "4K", "2K", "1080P", "720P", "480P"].filter { store.resolutions.contains($0) }
            let merged = Array(Set(resList + store.resolutions)).sorted()
            let items: [(label: String, value: String, count: Int?)] = [(label: "全部", value: "", count: nil)] + merged.map { (label: $0, value: $0, count: nil) }
            chipsRow(items, selected: filters.res) { v in
                filters.res = v
            }
        }
    }

    // MARK: - 版本 / 状态

    private var statusCard: some View {
        card("版本与入库状态") {
            let verItems: [(label: String, value: String, count: Int?)] = [
                (label: "全部版本", value: "", count: nil),
                (label: "无水印", value: "1", count: nil),
                (label: "普通", value: "2", count: nil)
            ]
            chipsRow(verItems, selected: filters.ver == 0 ? "" : "\(filters.ver)") { v in
                filters.ver = Int(v) ?? 0
            }
            Divider().opacity(0.3)
            let stItems: [(label: String, value: String, count: Int?)] = [
                (label: "全部状态", value: "", count: nil),
                (label: "已入库", value: "ok", count: nil),
                (label: "离线中", value: "mid", count: nil),
                (label: "未离线", value: "no", count: nil)
            ]
            chipsRow(stItems, selected: filters.st) { v in
                filters.st = v
            }
        }
    }

    // MARK: - 女优（web 端演员筛选：搜索 + 头像 + 作品数 + 评分 + 显示更多 + 取消选中）

    private var actorCard: some View {
        card("女优（\(store.actors.count)）") {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                TextField("搜索女优名…", text: $actorQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: actorQuery) { _, _ in actorLimit = 40 }
                if !actorQuery.isEmpty {
                    Button { actorQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 6) {
                ForEach(ActorSort.allCases) { s in
                    let on = actorSort == s
                    Button {
                        actorSort = s
                        actorLimit = 40
                    } label: {
                        Text(s.rawValue)
                            .font(.caption2.weight(on ? .semibold : .regular))
                            .foregroundStyle(on ? .pink : .secondary)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().fill(on ? Color.pink.opacity(0.15) : Color(.tertiarySystemFill)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("\(filteredActors.count) 位").font(.caption2).foregroundStyle(.secondary)
            }

            if let ai = filters.actor, let a = store.actors[safe: ai] {
                Button {
                    filters.actor = nil
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.pink)
                        Text("取消：\(a.n)").font(.caption.weight(.semibold)).foregroundStyle(.pink)
                        Spacer()
                        Text("已选").font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.pink.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }

            let rows = Array(filteredActors.prefix(actorLimit))
            LazyVStack(spacing: 2) {
                ForEach(rows) { item in
                    actorRow(item.idx, item.actor)
                }
            }
            if filteredActors.count > actorLimit {
                Button {
                    actorLimit += 80
                } label: {
                    Text("显示更多（还有 \(filteredActors.count - actorLimit) 位）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.pink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
            if filteredActors.isEmpty {
                Text("没有匹配的女优").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            }
        }
    }

    private func actorRow(_ idx: Int, _ a: Actor) -> some View {
        let on = filters.actor == idx
        return Button {
            filters.actor = on ? nil : idx
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    if a.av.isEmpty {
                        Circle().fill(
                            LinearGradient(
                                colors: [Color(red: 0.91, green: 0.24, blue: 0.55), Color(red: 0.36, green: 0.25, blue: 0.84)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        Text(String(a.n.prefix(1)))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        CoverImage(urls: avatarURLs(idx, a), maxPixel: 140)
                    }
                }
                .frame(width: 30, height: 30)
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.n).font(.caption).lineLimit(1).foregroundStyle(.primary)
                    Text("\(a.c) 部 · ★ \(String(format: "%.2f", a.s))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if on {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.pink)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(on ? Color.pink.opacity(0.15) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func avatarURLs(_ idx: Int, _ a: Actor) -> [URL] {
        var out: [URL] = []
        if let u = APIClient.shared.actorAvatar(idx, actor: a) { out.append(u) }
        if let u = APIClient.shared.actorAvatar(idx) { out.append(u) }
        return out
    }

    // MARK: - 片商 / 系列

    private var makerCard: some View {
        card("片商") {
            searchField("搜索片商…", text: $makerQuery)
            if !filters.maker.isEmpty {
                Button { filters.maker = "" } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.pink)
                        Text("取消：\(filters.maker)").font(.caption.weight(.semibold)).foregroundStyle(.pink)
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
            let rows = Array(filteredMakers.prefix(makerLimit))
            LazyVStack(spacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, item in
                    let on = filters.maker == item.0
                    Button {
                        filters.maker = on ? "" : item.0
                    } label: {
                        HStack {
                            Text(item.0).font(.caption).lineLimit(1).foregroundStyle(.primary)
                            Spacer()
                            Text("\(item.1)").font(.caption2).foregroundStyle(.secondary)
                            if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(.pink) }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9).fill(on ? Color.pink.opacity(0.15) : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            if filteredMakers.count > makerLimit {
                Button("显示更多（还有 \(filteredMakers.count - makerLimit) 个）") {
                    makerLimit += 60
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.pink)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                .buttonStyle(.plain)
            }
        }
    }

    private var seriesCard: some View {
        card("系列") {
            searchField("搜索系列…", text: $seriesQuery)
            if !filters.series.isEmpty {
                Button { filters.series = "" } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.pink)
                        Text("取消：\(filters.series)").font(.caption.weight(.semibold)).foregroundStyle(.pink)
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
            let all = filteredSeries
            if all.isEmpty {
                Text("系列数据随详情加载，暂无可用系列")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                let rows = Array(all.prefix(seriesLimit))
                LazyVStack(spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, item in
                        let on = filters.series == item.0
                        Button {
                            filters.series = on ? "" : item.0
                        } label: {
                            HStack {
                                Text(item.0).font(.caption).lineLimit(1).foregroundStyle(.primary)
                                Spacer()
                                Text("\(item.1) 部").font(.caption2).foregroundStyle(.secondary)
                                if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(.pink) }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 9).fill(on ? Color.pink.opacity(0.15) : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if all.count > seriesLimit {
                    Button("显示更多（还有 \(all.count - seriesLimit) 个）") {
                        seriesLimit += 60
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.pink)
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func searchField(_ placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
    }
}
