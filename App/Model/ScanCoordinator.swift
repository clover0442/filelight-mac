// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import Foundation
import Observation
import SwiftUI

/// App-wide state shared by all windows: the scan cache (upstream `ScanManager`'s cache), the
/// list of open windows, and folders that arrive from outside (Dock, Services, `open -a`)
/// waiting for a window.
@MainActor
@Observable
final class ScanCoordinator {
    static let shared = ScanCoordinator()

    @ObservationIgnored let cache = ScanCache()
    @ObservationIgnored private var models: [ObjectIdentifier: WeakModel] = [:]
    /// The model of the window that was key most recently.
    @ObservationIgnored private weak var activeModel: AppModel?
    @ObservationIgnored var openWindow: OpenWindowAction?

    /// Folders to show that no window has taken yet.
    private(set) var pendingOpens: [URL] = []

    private struct WeakModel {
        weak var model: AppModel?
    }

    func register(_ model: AppModel) {
        models[ObjectIdentifier(model)] = WeakModel(model: model)
    }

    func windowBecameKey(_ model: AppModel) {
        activeModel = model
    }

    private var liveModels: [AppModel] {
        models = models.filter { $0.value.model != nil }
        return models.values.compactMap(\.model)
    }

    // MARK: Opening folders from outside

    /// Shows `urls` (folders) in windows: the frontmost window if it shows nothing yet, otherwise
    /// new windows.
    func open(_ urls: [URL]) {
        var remaining = urls.filter(\.isFileURL)
        let emptyWindow = activeModel.flatMap { $0.phase == .empty ? $0 : nil }
            ?? liveModels.first { $0.phase == .empty }
        if let model = emptyWindow, let first = remaining.first {
            model.open(first)
            remaining.removeFirst()
        }
        for url in remaining {
            pendingOpens.append(url)
            // Before the first window appears there is no action yet; that window claims it.
            openWindow?.callAsFunction(id: FilelightApp.mainWindowID)
        }
    }

    /// Called by a window when it appears: the folder it should show, if any.
    func claimPendingOpen() -> URL? {
        pendingOpens.isEmpty ? nil : pendingOpens.removeFirst()
    }

    // MARK: Keeping windows in step

    /// Items were deleted or moved to the Trash in `sender`: drop them from the cache and from
    /// every other window's scan.
    func itemsRemoved(_ paths: [String], by sender: AppModel) {
        let cache = self.cache
        Task { await cache.removeEntries(atPaths: paths) }
        for model in liveModels where model !== sender {
            model.removeEntries(atPaths: paths)
        }
    }
}
