// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import Foundation

/// Finder-style actions on files (upstream contextMenuContext.cpp, with KIO replaced by AppKit).
@MainActor
enum FileActions {
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func showInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Copies POSIX paths as text (one per line) and as file URLs, like Finder's Copy as Pathname.
    static func copyPaths(_ urls: [URL]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
        pasteboard.setString(urls.map { $0.path(percentEncoded: false) }.joined(separator: "\n"), forType: .string)
    }

    /// Opens the folder in Terminal (or the app chosen in Settings).
    static func openInTerminal(_ folder: URL, bundleIdentifier: String) {
        let workspace = NSWorkspace.shared
        guard let application = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier)
            ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        workspace.open([folder], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration(),
                       completionHandler: nil)
    }

    /// Display name and icon as Finder shows them (packages get their own name and icon).
    static func icon(for url: URL) -> NSImage {
        NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
    }

    static func displayName(for url: URL) -> String {
        FileManager.default.displayName(atPath: url.path(percentEncoded: false))
    }

    /// Applications that can show a folder in a terminal, for Settings.
    static func terminalApplications() -> [(name: String, bundleIdentifier: String)] {
        let candidates = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
                          "net.kovidgoyal.kitty", "io.alacritty", "com.github.wez.wezterm"]
        return candidates.compactMap { identifier in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return nil }
            return (FileManager.default.displayName(atPath: url.path(percentEncoded: false)), identifier)
        }
    }
}

/// Details for the inspector, read on demand because the scan stores only allocated size.
struct ItemDetails: Equatable {
    var logicalSize: Int64?
    var allocatedSize: Int64?
    var kind: String?
    var modified: Date?
    var isPackage = false
    var isUbiquitousPlaceholder = false

    static func load(_ url: URL) -> ItemDetails {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .totalFileAllocatedSizeKey, .localizedTypeDescriptionKey,
                                         .contentModificationDateKey, .isPackageKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return ItemDetails() }
        return ItemDetails(
            logicalSize: values.fileSize.map { Int64($0) },
            allocatedSize: values.totalFileAllocatedSize.map { Int64($0) },
            kind: values.localizedTypeDescription,
            modified: values.contentModificationDate,
            isPackage: values.isPackage ?? false,
            isUbiquitousPlaceholder: values.ubiquitousItemDownloadingStatus == .notDownloaded
        )
    }
}
