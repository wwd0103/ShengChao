import SwiftUI
import AppKit

/// 菜单栏图标：直接用声潮 logo 的波形（去掉黑色圆角底），
/// 做成模板图（isTemplate=true），菜单栏深浅色下自动适配为黑/白。
enum MenuBarIcon {
    static let image: NSImage = make()

    private static func make() -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        guard let sym = NSImage(systemSymbolName: "waveform", accessibilityDescription: "声潮")?
            .withSymbolConfiguration(config) else {
            return NSImage(systemSymbolName: "waveform", accessibilityDescription: "声潮") ?? NSImage()
        }
        // 画布留一点上下呼吸空间，菜单栏高度约 18pt
        let canvas = NSSize(width: max(sym.size.width, 18), height: 18)
        let img = NSImage(size: canvas, flipped: false) { rect in
            let target = NSRect(x: (rect.width - sym.size.width) / 2,
                                y: (rect.height - sym.size.height) / 2,
                                width: sym.size.width,
                                height: sym.size.height)
            sym.draw(in: target)
            return true
        }
        img.isTemplate = true
        return img
    }
}

/// 菜单栏迷你播放器（MenuBarExtra，.window 样式）
struct MenuBarPlayerView: View {
    @ObservedObject private var library = AudioLibrary.shared
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 当前曲目
            HStack(spacing: 10) {
                CoverArtwork(artwork: library.currentTrack?.artwork,
                             fallbackName: library.currentTrack?.title ?? "music",
                             size: 20)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(library.currentTrack?.title ?? "未在播放")
                        .font(.headline)
                        .lineLimit(1)
                    Text(library.currentTrack.map { "\($0.artist) — \($0.album)" } ?? "选择一首歌曲开始播放")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            Divider()

            // 传输控制 + 随机/循环
            HStack(spacing: 18) {
                Button { library.isShuffled.toggle() } label: {
                    Image(systemName: "shuffle")
                        .foregroundStyle(library.isShuffled ? Color.accentColor : Color.secondary)
                }
                .help(library.isShuffled ? "随机播放：开" : "随机播放：关")

                Button { library.previous() } label: {
                    Image(systemName: "backward.fill")
                }
                .disabled(library.tracks.isEmpty)

                Button { library.togglePlay() } label: {
                    Image(systemName: library.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                }
                .disabled(library.currentTrack == nil)

                Button { library.next() } label: {
                    Image(systemName: "forward.fill")
                }
                .disabled(library.tracks.isEmpty)

                Button {
                    switch library.repeatMode {
                    case .off: library.repeatMode = .all
                    case .all: library.repeatMode = .one
                    case .one: library.repeatMode = .off
                    }
                } label: {
                    Image(systemName: library.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(library.repeatMode == .off ? Color.secondary : Color.accentColor)
                }
                .help(library.repeatMode == .one ? "单曲循环" : (library.repeatMode == .all ? "列表循环" : "不循环"))

                Spacer(minLength: 0)

                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    for w in NSApp.windows where w.title == "声潮" && w.level != .floating {
                        w.makeKeyAndOrderFront(nil)
                    }
                } label: {
                    Image(systemName: "macwindow")
                }
                .help("打开主窗口")
            }
            .buttonStyle(.plain)
            .font(.system(size: 15, weight: .semibold))

            // 进度（只读展示）
            if let dur = library.currentTrack?.duration, dur > 0 {
                VStack(spacing: 3) {
                    ProgressView(value: min(max(library.currentTime / dur, 0), 1))
                        .progressViewStyle(.linear)
                    HStack {
                        Text(library.formatTime(library.currentTime))
                        Spacer()
                        Text(library.formatTime(dur))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            Divider()

            // 工具
            HStack(spacing: 8) {
                Button {
                    Task { await library.downloadAllMissingLyrics() }
                } label: {
                    HStack(spacing: 5) {
                        if library.lyricsDownloading {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "text.append")
                        }
                        Text("补齐缺失歌词")
                    }
                }
                .disabled(library.lyricsDownloading || library.albums.isEmpty)
                .help("从 lrclib.net 为整个曲库中缺少 .lrc 的曲目下载歌词")

                Spacer(minLength: 0)

                Button("退出") { NSApp.terminate(nil) }
                    .help("退出声潮")
            }
            .font(.caption)
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 290)
    }
}
