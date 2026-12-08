import Foundation
import MediaPlayer
import AppKit

/// 系统级「正在播放」集成：
/// - 媒体键（键盘播放/暂停、AirPods 手势）
/// - 控制中心 / 锁屏 显示曲目、封面、进度，并可拖动进度
///
/// 由 `AudioLibrary.init` 调 `installCommands()` 注册一次；
/// 切歌 / 播放暂停 / 拖动进度后调用 `sync()` 把状态推送给系统。
@MainActor
final class NowPlayingController {
    static let shared = NowPlayingController()
    private var installed = false

    func installCommands() {
        guard !installed else { return }
        installed = true
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { _ in
            Task { @MainActor in
                if !AudioLibrary.shared.isPlaying { AudioLibrary.shared.togglePlay() }
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in
                if AudioLibrary.shared.isPlaying { AudioLibrary.shared.togglePlay() }
            }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in AudioLibrary.shared.togglePlay() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { _ in
            Task { @MainActor in AudioLibrary.shared.next() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { _ in
            Task { @MainActor in AudioLibrary.shared.previous() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in AudioLibrary.shared.seek(to: e.positionTime) }
            return .success
        }
        // 不在这里 sync()：本方法可能在 AudioLibrary 初始化期间被调用，
        // 此时访问 AudioLibrary.shared 会造成 dispatch_once 递归锁（实测 SIGTRAP 崩溃）
    }

    /// 用户是否启用了系统「正在播放」集成（设置 → 播放，默认开启）
    private var isEnabled: Bool {
        let key = "nowPlayingEnabled"
        return UserDefaults.standard.object(forKey: key) == nil
            ? true
            : UserDefaults.standard.bool(forKey: key)
    }

    /// 关闭集成：清空控制中心/锁屏信息
    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    /// 把当前曲目/播放状态/进度同步给系统（切歌、播放暂停、seek 后调用）
    func sync() {
        guard isEnabled else { clear(); return }
        let lib = AudioLibrary.shared
        guard let track = lib.currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: lib.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: lib.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExternalContentIdentifier: track.url.path
        ]
        if let art = track.artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: art.size) { _ in art }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = lib.isPlaying ? .playing : .paused
    }
}
