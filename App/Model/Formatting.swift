// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import Foundation

enum Format {
    /// Sizes as Finder shows them (decimal units).
    static func bytes(_ value: UInt64) -> String {
        Int64(clamping: value).formatted(.byteCount(style: .file))
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number)
    }

    static func percent(_ part: UInt64, of whole: UInt64) -> String {
        guard whole > 0 else { return "" }
        let fraction = Double(part) / Double(whole)
        if fraction > 0, fraction < 0.001 { return "<0.1%" }
        return fraction.formatted(.percent.precision(.fractionLength(fraction < 0.1 ? 1 : 0)))
    }

    /// `/Users/name/Documents` → `~/Documents`, for compact display.
    static func abbreviatedPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    static func items(_ value: Int) -> String {
        String(localized: "\(value) items", comment: "Number of files and folders inside a folder")
    }
}

extension FileTree {
    /// The name to show for an item. The root of a scan stores its whole path, so it gets
    /// Finder's name for the folder instead ("Macintosh HD" for "/").
    func displayName(_ node: NodeID) -> String {
        node == root ? FileManager.default.displayName(atPath: rootPath) : name(node)
    }
}
