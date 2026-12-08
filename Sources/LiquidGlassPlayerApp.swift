import SwiftUI
import AppKit

// MARK: - 数据模型（演示用，后续接真实扫描）

struct Album: Identifiable {
    let id = UUID()
    let name: String
    let artist: String
    let year: String
    let coverColors: [Color]
    let symbol: String
}

struct Track: Identifiable {
    let id = UUID()
    let title: String
    let artist: String
    let album: String
    let duration: String
}

// MARK: - 演示数据

let demoAlbums: [Album] = [
    Album(name: "Midnight Sessions", artist: "Aurora Waves", year: "2024",
          coverColors: [.indigo, .purple], symbol: "moon.stars.fill"),
    Album(name: "Neon Bloom", artist: "Velvet Circuit", year: "2023",
          coverColors: [.pink, .orange], symbol: "sparkles"),
    Album(name: "Northern Lights", artist: "Polar Echo", year: "2025",
          coverColors: [.teal, .cyan], symbol: "wand.and.stars"),
    Album(name: "Velvet Hour", artist: "The Nightjars", year: "2022",
          coverColors: [.red, .brown], symbol: "music.note"),
    Album(name: "Coastal Drift", artist: "Sea Glass", year: "2024",
          coverColors: [.blue, .mint], symbol: "water.waves"),
    Album(name: "Ember & Ash", artist: "Pyre", year: "2023",
          coverColors: [.orange, .red], symbol: "flame.fill"),
    Album(name: "Paper Lanterns", artist: "Ink & Oak", year: "2021",
          coverColors: [.yellow, .orange], symbol: "lightbulb.fill"),
    Album(name: "Frostline", artist: "Glacier", year: "2025",
          coverColors: [.cyan, .blue], symbol: "snowflake"),
]

let sidebarItems: [(name: String, icon: String)] = [
    ("最近播放", "clock"),
    ("歌曲", "music.note"),
    ("专辑", "square.stack"),
    ("艺术家", "person.2"),
    ("收藏", "heart"),
    ("播放列表", "list.bullet"),
]

let nowPlayingTrack = Track(
    title: "Midnight Bloom",
    artist: "Aurora Waves",
    album: "Midnight Sessions",
    duration: "4:32"
)

// MARK: - App 入口

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 崩溃诊断：写 session.marker（正常退出删除），崩溃/异常退出时落最小现场
        CrashGuard.startSession()
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        // 每次启动重置悬浮窗开关，避免与真实窗口状态不同步
        UserDefaults.standard.set(false, forKey: "floatingOpen")
        // 保险：若主窗口被系统恢复成全屏（上次退出时处于全屏等），启动后立即退回窗口态
        preventFullScreenOnLaunch()
        // 启动动画（液态玻璃音符，1.2s 后自动淡出）
        SplashWindowController.shared.show()
        // 系统「正在播放」集成（媒体键/控制中心）——放在这里而不是 AudioLibrary.init，
        // 避免单例初始化期间递归访问 AudioLibrary.shared 导致 dispatch_once 死锁
        NowPlayingController.shared.installCommands()
    }

    /// 轮询检测主窗口是否以全屏启动（约 2.4s 内），是则退出全屏回到窗口态。
    /// 注意：SwiftUI 恢复全屏时窗口直接以全屏态创建，不触发 didEnterFullScreen，
    /// 因此用轮询 styleMask 而非通知。
    private func preventFullScreenOnLaunch() {
        // 设置里可以关掉这个保险（默认开）
        if let v = UserDefaults.standard.object(forKey: "stayWindowedOnLaunch") as? Bool, v == false { return }
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { t in
            tries += 1
            guard tries <= 8 else { t.invalidate(); return }
            guard let main = NSApp.windows.first(where: { w in w.title == "声潮" && w.level != .floating }) else { return }
            guard main.styleMask.contains(.fullScreen) else { return }
            main.toggleFullScreen(nil) // 退出全屏回窗口态
            t.invalidate()
        }
    }

    /// 正常退出：清除崩溃 marker（否则下次启动会记录一次「上次异常结束」）
    func applicationWillTerminate(_ notification: Notification) {
        CrashGuard.markCleanExit()
    }
}

@main
struct LiquidGlassPlayerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1150, height: 740)
        .windowResizability(.contentMinSize)

        Window("悬浮窗", id: "floating") {
            FloatingPlayerView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowLevel(.floating)
        .windowResizability(.contentSize)

        // 菜单栏迷你播放器（轻量常驻）
        MenuBarExtra {
            MenuBarPlayerView()
        } label: {
            // 声潮 logo（白色波形，去黑底），模板图自动适配菜单栏深浅色
            Image(nsImage: MenuBarIcon.image)
                .accessibilityLabel("声潮")
        }
        .menuBarExtraStyle(.window)
    }
}
