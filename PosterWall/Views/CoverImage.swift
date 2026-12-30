import SwiftUI
import UIKit
import ImageIO

/// 图片缓存：
/// - 内存：NSCache 解码后降采样图（按 URL + 目标像素分键）
/// - 磁盘：独立 URLCache（400MB）持久化原图响应，离线/回看秒出
/// - 解码：ImageIO 在后台线程直接降采样到显示尺寸，避免主线程解码全尺寸大图造成掉帧
/// - 同一 URL 并发请求合并（in-flight dedupe）
final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let lock = NSLock()
    private var inflight: [String: Task<UIImage?, Never>] = [:]

    private init() {
        cache.countLimit = 900
        cache.totalCostLimit = 160 * 1024 * 1024
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: 400 * 1024 * 1024,
            diskPath: "pw_image_cache"
        )
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.timeoutIntervalForRequest = 20
        cfg.httpMaximumConnectionsPerHost = 5
        session = URLSession(configuration: cfg)
    }

    private func keyString(_ url: URL, _ maxPixel: CGFloat) -> String {
        let port = url.port.map { ":\($0)" } ?? ""
        let query = url.query.map { "?\($0)" } ?? ""
        let raw = "\(url.scheme ?? "")://\(url.host ?? "")\(port)\(url.path)\(query)"
        return "\(Int(maxPixel))@\(raw)"
    }

    func memory(_ url: URL, maxPixel: CGFloat = 520) -> UIImage? {
        cache.object(forKey: keyString(url, maxPixel) as NSString)
    }

    func image(for url: URL, maxPixel: CGFloat = 520) async -> UIImage? {
        let key = keyString(url, maxPixel)
        if let hit = cache.object(forKey: key as NSString) { return hit }

        lock.lock()
        if let running = inflight[key] {
            lock.unlock()
            return await running.value
        }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self = self else { return nil }
            // 失败重试一次（网络抖动 / 服务端短暂繁忙）
            for attempt in 0..<2 {
                var req = URLRequest(url: url)
                req.cachePolicy = .returnCacheDataElseLoad
                req.timeoutInterval = 18
                if let (data, resp) = try? await self.session.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let img = ImageCache.downsample(data: data, maxPixel: maxPixel) {
                    self.cache.setObject(img, forKey: key as NSString, cost: data.count / 2)
                    return img
                }
                if attempt == 0 { try? await Task.sleep(nanoseconds: 500_000_000) }
            }
            return nil
        }
        inflight[key] = task
        lock.unlock()
        let result = await task.value
        lock.lock()
        inflight.removeValue(forKey: key)
        lock.unlock()
        return result
    }

    static func downsample(data: Data, maxPixel: CGFloat) -> UIImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else {
            return UIImage(data: data)
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(64, maxPixel))
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return UIImage(data: data)
    }

    /// 滚动预取：只排队尚未命中内存的图片，优先级低
    func prefetch(_ urls: [URL], maxPixel: CGFloat = 520) {
        var count = 0
        for u in urls {
            if memory(u, maxPixel: maxPixel) != nil { continue }
            Task(priority: .utility) { _ = await self.image(for: u, maxPixel: maxPixel) }
            count += 1
            if count >= 12 { break }
        }
    }

    /// 清空内存 + 磁盘缓存
    func clearAll() {
        cache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    var diskUsage: Int {
        session.configuration.urlCache?.currentDiskUsage ?? 0
    }
}

struct CoverImage: View {
    let urls: [URL]
    var showProgress: Bool = false
    var fit: Bool = false
    var maxPixel: CGFloat = 520

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let img = image {
                Image(uiImage: img)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: fit ? .fit : .fill)
            } else {
                Rectangle()
                    .fill(Color(.systemGray5).opacity(0.35))
                    .overlay {
                        if showProgress { ProgressView().scaleEffect(0.7) }
                    }
            }
        }
        .task(id: urls) { await resolve() }
    }

    private func resolve() async {
        if let first = urls.first, let hit = ImageCache.shared.memory(first, maxPixel: maxPixel) {
            image = hit
            return
        }
        // 注意：刷新/复用视图时不清空已显示的图片，新图加载成功后再替换，避免下拉刷新后整屏变白
        for u in urls {
            if Task.isCancelled { return }
            if let img = await ImageCache.shared.image(for: u, maxPixel: maxPixel) {
                if !Task.isCancelled { image = img }
                return
            }
        }
    }
}
