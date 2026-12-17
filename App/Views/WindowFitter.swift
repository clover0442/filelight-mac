// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import SwiftUI

/// Keeps the window inside its screen's visible area when the app, not the person, sizes it. On
/// the 1024 by 768 display of the macOS 26 CI runner the window opened wider than the screen,
/// with the whole inspector past the right edge; macOS 15 shrank the same window to fit.
struct WindowFitter: NSViewRepresentable {
    func makeNSView(context: Context) -> FitterView { FitterView() }
    func updateNSView(_ nsView: FitterView, context: Context) {}

    final class FitterView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowDidResize(_:)),
                                                   name: NSWindow.didResizeNotification, object: window)
            Task { @MainActor [weak self] in self?.fit() }
        }

        @objc private func windowDidResize(_ notification: Notification) {
            fit()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func isAccessibilityElement() -> Bool { false }

        private func fit() {
            // Sizes the person chose (a live resize) and full screen are left alone.
            guard let window, !window.inLiveResize, !window.styleMask.contains(.fullScreen),
                  let visible = (window.screen ?? NSScreen.main)?.visibleFrame,
                  let target = Self.fitted(window.frame, in: visible, minimum: window.minSize),
                  target != window.frame else { return }
            window.setFrame(target, display: true, animate: false)
        }

        /// `frame` moved and shrunk to lie inside `visible`, or nil when it already does or when
        /// `minimum` can't fit (then shrinking would only fight the window's own layout).
        static func fitted(_ frame: CGRect, in visible: CGRect, minimum: CGSize) -> CGRect? {
            guard !visible.contains(frame) else { return nil }
            let size = CGSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
            guard size.width >= minimum.width, size.height >= minimum.height else { return nil }
            let x = min(max(frame.minX, visible.minX), visible.maxX - size.width)
            let y = min(max(frame.minY, visible.minY), visible.maxY - size.height)
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
