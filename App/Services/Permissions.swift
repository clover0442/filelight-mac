// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import Foundation

enum Permissions {
    enum FullDiskAccess: Equatable {
        case granted
        case denied
        /// None of the probe locations exists, so it can't be told.
        case unknown
    }

    /// Files only readable with Full Disk Access. Reading one is the usual way to check, as
    /// macOS has no API that reports the setting.
    static let probePaths = [
        "/Library/Application Support/com.apple.TCC/TCC.db",
        NSHomeDirectory() + "/Library/Safari/Bookmarks.plist",
        NSHomeDirectory() + "/Library/Safari/CloudTabs.db",
    ]

    static func fullDiskAccessStatus() -> FullDiskAccess {
        for path in probePaths {
            let descriptor = open(path, O_RDONLY)
            if descriptor >= 0 {
                close(descriptor)
                return .granted
            }
            if errno == EPERM || errno == EACCES { return .denied }
        }
        return .unknown
    }

    static let fullDiskAccessSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    @MainActor
    static func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(fullDiskAccessSettingsURL)
    }
}
