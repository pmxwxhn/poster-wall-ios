import SwiftUI

struct ShotViewer: View {
    @Environment(\.dismiss) private var dismiss
    let urls: [URL]
    let title: String
    @State private var current = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { idx, u in
                        CoverImage(urls: [u], showProgress: true)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .onAppear { current = idx }
                    }
                }
                .padding(10)
            }
            .navigationTitle("\(title) · 截图 \(urls.count) 张")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
