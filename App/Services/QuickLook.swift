// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import Quartz

/// Feeds the shared Quick Look panel. The app delegate takes control of the panel (it is in the
/// responder chain of every window) and hands it to this object.
@MainActor
final class QuickLook: NSObject {
    static let shared = QuickLook()

    private(set) var items: [URL] = []

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// Shows `urls` in Quick Look, or closes the panel if it is open (Space toggles it).
    func toggle(_ urls: [URL]) {
        if isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        show(urls)
    }

    func show(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        items = urls
        let panel = QLPreviewPanel.shared()!
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    /// Keeps an open panel in step with the selection.
    func update(_ urls: [URL]) {
        guard isVisible, !urls.isEmpty, urls != items else { return }
        items = urls
        QLPreviewPanel.shared().reloadData()
    }
}

extension QuickLook: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        items.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items[index] as NSURL
    }
}
