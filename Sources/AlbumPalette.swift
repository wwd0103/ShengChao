import AppKit
import SwiftUI

/// 专辑配色：从封面提取出来的一整套「色场」，切歌时缓慢过渡。
struct AlbumPalette: Equatable {
    /// 主色：进度条填充、播放按钮光晕、歌词高亮基色
    var primary: Color
    /// 次色：背景渐变的另一端
    var secondary: Color
    /// 光晕色（大面积低透明度使用）
    var glow: Color
    /// 歌词高亮色（主色提亮，保证大字号可读）
    var highlight: Color
    /// 歌词「已唱」色：在 highlight 基础上再往白推，用于逐字扫描的高亮层
    var lyricBright: Color
    /// 封面平均亮度（0…1）：用于白天模式下播放栏按钮的前景反色
    var luminance: Double

    /// 黑白封面 / 提取失败时的中性色（保持原来的白系观感）
    static let neutral = AlbumPalette(
        primary: Color(white: 0.95),
        secondary: Color(white: 0.55),
        glow: Color(white: 0.92),
        highlight: Color(white: 0.99),
        lyricBright: Color(white: 1.0),
        luminance: 0.5
    )
}

/// 封面主色提取 + 进程内缓存（同一张封面只算一次）
enum AlbumColorExtractor {
    /// 提取主色：下采样 → 过滤近黑白 → k-means → 按「饱和度 × 占比」打分
    static func palette(from image: NSImage) -> AlbumPalette {
        guard let samples = rgbSamples(from: image, side: 24), !samples.isEmpty else {
            return .neutral
        }

        // 只保留有颜色的像素（近黑/近白/低饱和的封面会得到空集 → 中性色）
        let colorful = samples.filter { s in
            let hsb = rgbToHSB(s)
            return hsb.s > 0.15 && hsb.b > 0.12 && hsb.b < 0.96
        }
        guard colorful.count >= 6 else { return .neutral }

        let meanLuminance = samples.reduce(0.0) { partial, c in
            partial + (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b)
        } / Double(samples.count)

        let clusters = kMeans(colorful, k: 4, iterations: 8)
        guard !clusters.isEmpty else { return .neutral }

        // 打分：饱和度为主，占比为辅（大众的"主色"不等于面积最大的颜色）
        let scored = clusters.map { c -> (color: RGB, score: Double) in
            let hsb = rgbToHSB(c.center)
            let share = Double(c.count) / Double(colorful.count)
            return (c.center, hsb.s * 0.72 + share * 0.28)
        }.sorted { $0.score > $1.score }

        let primaryRGB = scored[0].color
        // 次色：色相与主色差得最远的那个（没有就取主色压暗）
        var secondaryRGB = scored.count > 1 ? scored[1].color : primaryRGB
        let primaryHue = rgbToHSB(primaryRGB).h
        for item in scored.dropFirst() {
            let diff = hueDistance(rgbToHSB(item.color).h, primaryHue)
            if diff > 0.08 { secondaryRGB = item.color; break }
        }

        let primary = uiColor(primaryRGB, saturationRange: 0.50...0.88, brightnessRange: 0.62...0.86)
        let secondary = uiColor(secondaryRGB, saturationRange: 0.45...0.80, brightnessRange: 0.35...0.55)
        let glow = uiColor(primaryRGB, saturationRange: 0.45...0.80, brightnessRange: 0.55...0.75)
        // 高亮色：主色往白里混 55%，大字号歌词不至于糊成一团
        let highlight = blend(primary, with: .white, ratio: 0.55)
        let lyricBright = vivid(blend(primary, with: .white, ratio: 0.34),
                                saturationBoost: 0.10,
                                brightness: 0.96)

        return AlbumPalette(primary: primary, secondary: secondary, glow: glow,
                            highlight: highlight, lyricBright: lyricBright, luminance: meanLuminance)
    }

    // MARK: - 取像素

    private struct RGB { var r: Double; var g: Double; var b: Double }

    private static func rgbSamples(from image: NSImage, side: Int) -> [RGB]? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = side, h = side
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var out: [RGB] = []
        out.reserveCapacity(w * h)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255
            guard a > 0.5 else { continue }
            out.append(RGB(r: Double(pixels[i]) / 255,
                           g: Double(pixels[i + 1]) / 255,
                           b: Double(pixels[i + 2]) / 255))
        }
        return out
    }

    // MARK: - k-means

    private static func kMeans(_ points: [RGB], k: Int, iterations: Int) -> [(center: RGB, count: Int)] {
        guard points.count >= k else { return points.map { ($0, 1) } }
        // 初始中心：等间隔取样，避免随机导致同一张封面结果飘
        var centers: [RGB] = (0..<k).map { i in
            points[(points.count - 1) * i / max(1, k - 1)]
        }
        var assignment = [Int](repeating: 0, count: points.count)

        for _ in 0..<iterations {
            for (i, p) in points.enumerated() {
                var best = 0
                var bestDist = Double.greatestFiniteMagnitude
                for (j, c) in centers.enumerated() {
                    let d = (p.r - c.r) * (p.r - c.r) + (p.g - c.g) * (p.g - c.g) + (p.b - c.b) * (p.b - c.b)
                    if d < bestDist { bestDist = d; best = j }
                }
                assignment[i] = best
            }
            var sums = [(r: Double, g: Double, b: Double, n: Int)](repeating: (0, 0, 0, 0), count: k)
            for (i, p) in points.enumerated() {
                let j = assignment[i]
                sums[j].r += p.r; sums[j].g += p.g; sums[j].b += p.b; sums[j].n += 1
            }
            for j in 0..<k where sums[j].n > 0 {
                centers[j] = RGB(r: sums[j].r / Double(sums[j].n),
                                 g: sums[j].g / Double(sums[j].n),
                                 b: sums[j].b / Double(sums[j].n))
            }
        }

        var counts = [Int](repeating: 0, count: k)
        for a in assignment { counts[a] += 1 }
        return centers.enumerated().compactMap { idx, c in
            counts[idx] > 0 ? (c, counts[idx]) : nil
        }
    }

    // MARK: - 颜色工具

    private static func rgbToHSB(_ c: RGB) -> (h: Double, s: Double, b: Double) {
        let maxV = max(c.r, max(c.g, c.b))
        let minV = min(c.r, min(c.g, c.b))
        let delta = maxV - minV
        var h: Double = 0
        if delta > 0.0001 {
            if maxV == c.r { h = ((c.g - c.b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxV == c.g { h = (c.b - c.r) / delta + 2 }
            else { h = (c.r - c.g) / delta + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        let s = maxV > 0 ? delta / maxV : 0
        return (h, s, maxV)
    }

    private static func hueDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b)
        return min(d, 1 - d)
    }

    /// 转成 UI 色：饱和度/亮度夹到可观区间，色相保持不变
    private static func uiColor(_ c: RGB,
                                saturationRange: ClosedRange<Double>,
                                brightnessRange: ClosedRange<Double>) -> Color {
        let hsb = rgbToHSB(c)
        let s = min(max(hsb.s, saturationRange.lowerBound), saturationRange.upperBound)
        let b = min(max(hsb.b, brightnessRange.lowerBound), brightnessRange.upperBound)
        return Color(hue: hsb.h, saturation: s, brightness: b)
    }

    /// 提亮同时保住饱和度：转 HSB 把 S 往上推、B 抬到接近满。
    /// 直接混白会让颜色发灰，所以已唱色走这条路。
    private static func vivid(_ base: Color, saturationBoost: Double, brightness: Double) -> Color {
        guard let c = NSColor(base).usingColorSpace(.deviceRGB) else { return base }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(nsColor: NSColor(
            hue: h,
            saturation: min(1.0, s * (1 + saturationBoost) + 0.05),
            brightness: min(1.0, max(b, brightness)),
            alpha: 1
        ))
    }

    private static func blend(_ base: Color, with other: Color, ratio: Double) -> Color {
        let a = NSColor(base).usingColorSpace(.sRGB) ?? .white
        let b = NSColor(other).usingColorSpace(.sRGB) ?? .white
        return Color(nsColor: NSColor(
            srgbRed: a.redComponent * (1 - ratio) + b.redComponent * ratio,
            green: a.greenComponent * (1 - ratio) + b.greenComponent * ratio,
            blue: a.blueComponent * (1 - ratio) + b.blueComponent * ratio,
            alpha: 1
        ))
    }
}

/// 进程内缓存：一次播放会话里同一张封面只提一次色
final class AlbumPaletteStore {
    static let shared = AlbumPaletteStore()

    private let lock = NSLock()
    private var cache: [ObjectIdentifier: AlbumPalette] = [:]

    func cached(for image: NSImage) -> AlbumPalette? {
        lock.lock(); defer { lock.unlock() }
        return cache[ObjectIdentifier(image)]
    }

    func store(_ palette: AlbumPalette, for image: NSImage) {
        lock.lock(); defer { lock.unlock() }
        cache[ObjectIdentifier(image)] = palette
    }
}
