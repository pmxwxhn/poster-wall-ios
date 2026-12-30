import SwiftUI

struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: WallStore
    @Binding var filters: WallFilters
    @State private var actorQuery = ""

    private var actorList: [(Int, Actor)] {
        let q = actorQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let arr = store.actors.enumerated().filter { q.isEmpty || $0.element.n.lowercased().contains(q) }
        return Array(arr.prefix(200))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("排序") {
                    Picker("方式", selection: $filters.sort) {
                        ForEach(SortMode.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("仅看收藏", isOn: $filters.onlyFav)
                }

                Section("演员（\(store.actors.count)）") {
                    TextField("搜索演员", text: $actorQuery)
                    if filters.actor != nil {
                        Button("清除演员筛选") { filters.actor = nil }.foregroundStyle(.pink)
                    }
                    ForEach(actorList, id: \.0) { idx, a in
                        Button {
                            filters.actor = filters.actor == idx ? nil : idx
                        } label: {
                            HStack {
                                Text(a.n).lineLimit(1)
                                Spacer()
                                Text("\(a.c)").font(.caption).foregroundStyle(.secondary)
                                if filters.actor == idx { Image(systemName: "checkmark").foregroundStyle(.pink) }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }

                Section("基础条件") {
                    Picker("年份", selection: $filters.year) {
                        Text("全部").tag("")
                        ForEach(store.years, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("清晰度", selection: $filters.res) {
                        Text("全部").tag("")
                        ForEach(store.resolutions, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("版本", selection: $filters.ver) {
                        Text("全部").tag(0)
                        Text("无水印").tag(1)
                        Text("普通").tag(2)
                    }
                    Picker("115 状态", selection: $filters.st) {
                        Text("全部").tag("")
                        Text("已入库").tag("ok")
                        Text("离线中").tag("mid")
                        Text("未离线").tag("no")
                    }
                }

                Section("片商") {
                    Picker("片商", selection: $filters.maker) {
                        Text("全部").tag("")
                        ForEach(Array(store.makers.prefix(150)), id: \.0) { name, cnt in
                            Text("\(name) (\(cnt))").tag(name)
                        }
                    }
                }
            }
            .navigationTitle("筛选与排序")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("重置") {
                        filters = WallFilters(sort: filters.sort)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }
}
