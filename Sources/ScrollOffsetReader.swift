import SwiftUI
import AppKit

/// 读取外层 NSScrollView 的滚动偏移（SwiftUI 的 preference 方案在这里不稳，
/// 直接监听 clipView 的 bounds 变化最可靠）。
struct ScrollOffsetReader: NSViewRepresentable {
    var onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> NSView { ProbeView(onChange: onChange) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ProbeView: NSView {
        private let onChange: (CGFloat) -> Void
        private var observer: NSObjectProtocol?

        init(onChange: @escaping (CGFloat) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard observer == nil, let clip = enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self] _ in
                guard let self, let clip = self.enclosingScrollView?.contentView else { return }
                self.onChange(clip.bounds.origin.y)
            }
            onChange(clip.bounds.origin.y)
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
