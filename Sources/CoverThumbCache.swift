import AppKit

/// 封面缩略图缓存：
/// 列表/卡片/播放栏里对同一张封面反复做「大图 → 小尺寸」实时缩放很耗 CPU/GPU，
/// 这里按「原图实例 + 目标最大边长」缓存一次缩略图（NSCache，随内存压力自动回收）。
final class CoverThumbCache {
    static let shared = CoverThumbCache()

    private let mem = NSCache<NSString, NSImage>()

    private init() {
        mem.countLimit = 400
    }

    /// 取缩略图（同步；仅在首次或尺寸变化时真正缩放）
    /// - Parameters:
    ///   - image: 原始封面（模型里持有的 NSImage）
    ///   - maxDimension: 目标最大边长（pt）。网格卡片/悬浮窗/播放栏统一 512 足够。
    func thumbnail(for image: NSImage, maxDimension: CGFloat = 512) -> NSImage {
        let key = "\(ObjectIdentifier(image).hashValue)-\(Int(maxDimension))" as NSString
        if let hit = mem.object(forKey: key) { return hit }
        let thumb = Self.downscale(image, maxSide: maxDimension)
        mem.setObject(thumb, forKey: key)
        return thumb
    }

    private static func downscale(_ image: NSImage, maxSide: CGFloat) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return image }
        let scale = maxSide / longest
        let newSize = NSSize(width: max(1, floor(size.width * scale)),
                             height: max(1, floor(size.height * scale)))

        // 用位图上下文直接绘制：比 lockFocus 快得多（滚动时每张新封面都要走这条路）
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(newSize.width),
                                         pixelsHigh: Int(newSize.height),
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return image }
        rep.size = newSize
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .medium          // high 太慢，medium 视觉上几乎无差
            image.draw(in: NSRect(origin: .zero, size: newSize),
                       from: .zero, operation: .copy, fraction: 1)
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: newSize)
        out.addRepresentation(rep)
        return out
    }
}

/// 扫描完成后在后台（主线程小步幅）预生成专辑封面缩略图，
/// 这样第一次滚动网格时不用现场解码 600×600 原图（100 张会明显卡顿）。
@MainActor
enum CoverThumbPrefetch {
    private static var task: Task<Void, Never>?

    static func start(albums: [AlbumGroup]) {
        task?.cancel()
        let images = albums.compactMap { $0.artwork }
        guard !images.isEmpty else { return }
        task = Task {
            for image in images {
                if Task.isCancelled { return }
                _ = CoverThumbCache.shared.thumbnail(for: image, maxDimension: 512)
                try? await Task.sleep(nanoseconds: 12_000_000)   // 每张间隔 12ms，不阻塞交互
            }
        }
    }
}
