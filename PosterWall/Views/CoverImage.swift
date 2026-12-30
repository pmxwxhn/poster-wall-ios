import SwiftUI

final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, UIImage>()

    init() {
        cache.countLimit = 600
        cache.totalCostLimit = 120 * 1024 * 1024
    }

    func memory(_ url: URL) -> UIImage? { cache.object(forKey: url.absoluteString as NSString) }

    func image(for url: URL) async -> UIImage? {
        if let hit = memory(url) { return hit }
        var req = URLRequest(url: url)
        req.cachePolicy = .returnCacheDataElseLoad
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let img = UIImage(data: data) else { return nil }
        cache.setObject(img, forKey: url.absoluteString as NSString, cost: data.count)
        return img
    }
}

struct CoverImage: View {
    let urls: [URL]
    var showProgress: Bool = false
    var fit: Bool = false

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let img = image {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: fit ? .fit : .fill)
            } else {
                Rectangle()
                    .fill(Color(.systemGray5).opacity(0.45))
                    .overlay {
                        if showProgress { ProgressView().scaleEffect(0.7) }
                    }
            }
        }
        .task(id: urls) { await resolve() }
    }

    private func resolve() async {
        image = nil
        for u in urls {
            if let img = await ImageCache.shared.image(for: u) {
                image = img
                return
            }
        }
    }
}
