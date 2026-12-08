import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// 生成 DMG 背景图：深色渐变 + 标题 + 版本 + 提示
let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "build/dmg-background.png"
let version = args.count > 2 ? args[2] : ""

let W = 660, H = 400
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8,
                          bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    exit(1)
}

// 深色渐变（呼应夜间模式）
let c1 = CGColor(red: 28/255, green: 30/255, blue: 36/255, alpha: 1)
let c2 = CGColor(red: 12/255, green: 13/255, blue: 16/255, alpha: 1)
let grad = CGGradient(colorsSpace: cs, colors: [c1, c2] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])

func draw(_ text: String, size: CGFloat, bold: Bool, y: CGFloat, color: CGColor) {
    let font = CTFontCreateWithName((bold ? "PingFangSC-Semibold" : "PingFangSC-Regular") as CFString, size, nil)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(cgColor: color) ?? .white
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    let b = CTLineGetBoundsWithOptions(line, [])
    ctx.textPosition = CGPoint(x: (CGFloat(W) - b.width) / 2, y: y)
    CTLineDraw(line, ctx)
}

let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
let grey = CGColor(red: 170/255, green: 178/255, blue: 190/255, alpha: 1)
let dim = CGColor(red: 140/255, green: 148/255, blue: 160/255, alpha: 1)

draw("声潮", size: 64, bold: true, y: CGFloat(H) - 46 - 74, color: white)
draw("液态玻璃播放器 · v\(version)", size: 20, bold: false, y: CGFloat(H) - 120 - 24, color: grey)
draw("拖入 Applications 文件夹即可安装", size: 16, bold: false, y: 40, color: dim)

guard let img = ctx.makeImage() else { exit(1) }
let url = URL(fileURLWithPath: out)
try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(dest, img, nil)
if CGImageDestinationFinalize(dest) { print("background: \(out)") } else { exit(1) }
