import SwiftUI
import AVKit

struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    let title: String

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.title = title
        let asset = makeAsset(url)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        vc.player = player
        player.play()
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}

    /// 公网播放需要携带口令网关的会话 Cookie；AVPlayer 默认不带 Cookie，需通过请求头注入
    private func makeAsset(_ url: URL) -> AVURLAsset {
        var headers: [String: String] = [:]
        if let cookies = HTTPCookieStorage.shared.cookies(for: url) {
            let cookie = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            if !cookie.isEmpty { headers["Cookie"] = cookie }
        }
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }
}

struct StreamPlayerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let code: String
    let title: String
    @State private var sourceIndex: Int
    @State private var maxSources = 1

    init(code: String, title: String, initialIndex: Int = 0) {
        self.code = code
        self.title = title
        _sourceIndex = State(initialValue: initialIndex)
    }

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
