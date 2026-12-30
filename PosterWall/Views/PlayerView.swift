import SwiftUI
import AVKit

struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    let title: String

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.title = title
        let player = AVPlayer(url: url)
        vc.player = player
        player.play()
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}
}

struct StreamPlayerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: WallStore
    let code: String
    let title: String
    @State private var sourceIndex = 0
    @State private var maxSources = 1

    var body: some View {
        let url = APIClient.shared.streamURL(code, index: sourceIndex)
        Group {
            if let u = url {
                PlayerView(url: u, title: title)
            } else {
                Text("播放地址不可用")
            }
        }
        .ignoresSafeArea()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(0..<maxSources, id: \.self) { i in
                        Button("源 \(i + 1)") { sourceIndex = i }
                    }
                } label: {
                    Label("切换源", systemImage: "switch.2")
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button("关闭") { dismiss() }
            }
        }
        .task {
            // 探测可用源数量（最多 6 个）
            var count = 1
            for i in 1..<6 {
                guard let u = APIClient.shared.streamURL(code, index: i) else { break }
                var req = URLRequest(url: u)
                req.httpMethod = "HEAD"
                req.timeoutInterval = 3
                if let (_, r) = try? await URLSession.shared.data(for: req),
                   (200..<300).contains((r as? HTTPURLResponse)?.statusCode ?? 0) {
                    count = i + 1
                } else { break }
            }
            maxSources = count
        }
    }
}
