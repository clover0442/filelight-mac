// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

/// Back and forward lists of folder paths for one window, like a browser's.
struct NavigationHistory: Equatable, Sendable {
    private(set) var current: String?
    private(set) var back: [String] = []
    private(set) var forward: [String] = []

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    /// Records a visit to `path`. Visiting the current path again changes nothing.
    mutating func visit(_ path: String) {
        guard path != current else { return }
        if let current { back.append(current) }
        current = path
        forward.removeAll()
    }

    /// Moves back one step and returns the path to show, or nil if there is none.
    mutating func goBack() -> String? {
        guard let previous = back.popLast() else { return nil }
        if let current { forward.append(current) }
        current = previous
        return previous
    }

    mutating func goForward() -> String? {
        guard let next = forward.popLast() else { return nil }
        if let current { back.append(current) }
        current = next
        return next
    }

    /// Replaces the current entry without adding history, for example when the folder shown
    /// was deleted and the window falls back to its parent.
    mutating func replaceCurrent(with path: String) {
        current = path
    }
}
