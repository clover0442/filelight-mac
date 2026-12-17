// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import os
import SwiftUI

/// Keeps the window inside its screen's visible area when the app, not the person, sizes it. On
/// the 1024 by 768 display of the macOS 26 CI runner the window opened wider than the screen,
/// with the whole inspector past the right edge; macOS 15 shrank the same window to fit.
struct WindowFitter: NSViewRepresentable {
    /// Window sizing decisions, for `log stream --predicate 'category == "window"' --level debug`.
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Filelight", category: "window")

    func makeNSView(context: Context) -> FitterView { FitterView() }
    func updateNSView(_ nsView: FitterView, context: Context) {}

    final class FitterView: NSView {
        private static var log: Logger { WindowFitter.log }
        /// Corrections close together mean the layout keeps growing the window back; past this
        /// many the fitter stops rather than fight it.
        private static let correctionLimit = 4
        private var isFitScheduled = false
        private var corrections: [Date] = []
        private var blockedRetries = 0
        private var traces = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowDidResize(_:)),
                                                   name: NSWindow.didResizeNotification, object: window)
            scheduleFit("appeared")
            // Once more after the first layouts, which can still change the window's minimum size.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.fit("settled")
            }
        }

        @objc private func windowDidResize(_ notification: Notification) {
            scheduleFit("resized")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func isAccessibilityElement() -> Bool { false }

        /// Fits once the layout pass that moved the window has finished: a frame set from inside
        /// that pass can be replaced when the split view completes its own change.
        private func scheduleFit(_ reason: String, after delay: Duration = .zero) {
            guard !isFitScheduled else { return }
            isFitScheduled = true
            Task { @MainActor [weak self] in
                if delay > .zero { try? await Task.sleep(for: delay) }
                guard let self else { return }
                isFitScheduled = false
                fit(reason)
            }
        }

        private func fit(_ reason: String) {
            guard let window else { return }
            let visible = (window.screen ?? NSScreen.main)?.visibleFrame
            let target = visible.flatMap { Self.fitted(window.frame, in: $0, minimum: window.minSize) }
            trace(reason, window: window, visible: visible, target: target)
            // Sizes the person chose (a live resize) and full screen are left alone.
            guard !window.inLiveResize, !window.styleMask.contains(.fullScreen),
                  let visible, !visible.contains(window.frame) else { return }
            guard let target else {
                // The minimum size doesn't fit the screen, yet: SwiftUI lowers it a layout or two
                // after the window opens (see DetailView.minimumWidth), without resizing the window.
                if blockedRetries < 8 {
                    blockedRetries += 1
                    scheduleFit("waited for the minimum", after: .milliseconds(250))
                }
                return
            }
            blockedRetries = 0
            guard target != window.frame else { return }
            let now = Date()
            corrections = corrections.filter { now.timeIntervalSince($0) < 2 } + [now]
            guard corrections.count <= Self.correctionLimit else {
                Self.log.notice("Window still off-screen after \(Self.correctionLimit) corrections; leaving it")
                return
            }
            window.setFrame(target, display: true, animate: false)
        }

        /// What the window, its limits and its split views looked like, for diagnosing windows that
        /// open off-screen (`log stream --predicate 'category == "window"' --level debug`).
        private func trace(_ reason: String, window: NSWindow, visible: CGRect?, target: CGRect?) {
            guard traces < 40 else { return }
            traces += 1
            let frame = String(describing: window.frame), minimum = String(describing: window.minSize)
            let contentMinimum = String(describing: window.contentMinSize)
            let screen = visible.map { String(describing: $0) } ?? "none"
            let fitted = target.map { String(describing: $0) } ?? "none"
            let live = window.inLiveResize
            let message = "\(reason): frame \(frame) min \(minimum) contentMin \(contentMinimum) visible \(screen) "
                + "live \(live) fitted \(fitted)"
            Self.log.debug("\(message, privacy: .public)")
            let splits = Self.splitDescriptions(window)
            Self.log.debug("split views: \(splits, privacy: .public)")
        }

        private static func splitDescriptions(_ window: NSWindow) -> String {
            var lines: [String] = []
            var controllers: [NSViewController] = window.contentViewController.map { [$0] } ?? []
            while let controller = controllers.popLast() {
                if let split = controller as? NSSplitViewController {
                    let items = split.splitViewItems.map { item in
                        "[behavior \(item.behavior.rawValue) collapse \(item.collapseBehavior.rawValue) "
                            + "collapsed \(item.isCollapsed) min \(item.minimumThickness) max \(item.maximumThickness) "
                            + "hold \(item.holdingPriority.rawValue) width \(item.viewController.view.frame.width)]"
                    }
                    lines.append("\(type(of: split)) \(items.joined(separator: " "))")
                }
                controllers.append(contentsOf: controller.children)
            }
            var views: [NSView] = window.contentView.map { [$0] } ?? []
            while let view = views.popLast() {
                if let split = view as? NSSplitView {
                    let widths = split.arrangedSubviews.map { "\($0.frame.width) inset \($0.safeAreaInsets.left)" }
                        .joined(separator: ", ")
                    lines.append("\(type(of: split)) vertical \(split.isVertical) widths [\(widths)] "
                        + "fitting \(split.fittingSize.width)")
                }
                views.append(contentsOf: view.subviews)
            }
            return lines.isEmpty ? "none" : lines.joined(separator: "; ")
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
