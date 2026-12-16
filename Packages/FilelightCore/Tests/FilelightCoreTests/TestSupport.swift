// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import Foundation
@testable import FilelightCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A temporary directory that is removed when the value is deinitialised.
final class TemporaryDirectory {
    let path: String

    init() throws {
        let base = FileTree.normalise(NSTemporaryDirectory())
        path = base + "/filelight-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        // Resolve /tmp -> /private/tmp on macOS so paths match what the scanner reports.
        _ = path
    }

    deinit {
        _ = chmodRecursively(path)
        try? FileManager.default.removeItem(atPath: path)
    }

    func file(_ relative: String, bytes: Int) throws {
        let full = path + "/" + relative
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        let data = Data((0 ..< bytes).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) | 1 })
        guard FileManager.default.createFile(atPath: full, contents: data) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func directory(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path + "/" + relative, withIntermediateDirectories: true)
    }

    func symlink(_ relative: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path + "/" + relative, withDestinationPath: destination)
    }

    func hardLink(_ relative: String, to existing: String) throws {
        try FileManager.default.linkItem(atPath: path + "/" + existing, toPath: path + "/" + relative)
    }

    func sparseFile(_ relative: String, length: Int) throws {
        let full = path + "/" + relative
        guard FileManager.default.createFile(atPath: full, contents: nil), truncate(full, off_t(length)) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Upstream's autotests/iterator-tree.in, with the symlink and hard link its CMake added.
    static func iteratorTree() throws -> TemporaryDirectory {
        let tree = try TemporaryDirectory()
        try tree.file("bar", bytes: 7681)
        try tree.file("foo/.keep", bytes: 0)
        try tree.file("Con 자백/.keep", bytes: 0)
        try tree.symlink("symlink", to: tree.path + "/bar")
        try tree.hardLink("link", to: "bar")
        return tree
    }

    private func chmodRecursively(_ path: String) -> Bool {
        chmod(path, 0o755)
        guard let children = try? FileManager.default.contentsOfDirectory(atPath: path) else { return true }
        for child in children {
            var info = stat()
            if lstat(path + "/" + child, &info) == 0, UInt32(info.st_mode) & 0o170000 == 0o040000 {
                _ = chmodRecursively(path + "/" + child)
            }
        }
        return true
    }
}

/// Allocated bytes of one path (`st_blocks * 512`), the independent reference for sizes.
func allocatedSize(_ path: String) -> UInt64 {
    var info = stat()
    guard lstat(path, &info) == 0 else { return 0 }
    return UInt64(info.st_blocks) * 512
}

/// An independent re-implementation of "total allocated bytes of regular files below path,
/// each inode once" using FileManager + lstat, to check the scanner against.
func oracleTotal(_ root: String) -> (bytes: UInt64, entries: Int) {
    var seen = Set<[UInt64]>()
    var bytes: UInt64 = 0
    var entries = 0
    guard let enumerator = FileManager.default.enumerator(atPath: root) else { return (0, 0) }
    while let relative = enumerator.nextObject() as? String {
        var info = stat()
        guard lstat(root + "/" + relative, &info) == 0 else { continue }
        let type = UInt32(info.st_mode) & 0o170000
        if type == 0o040000 {
            entries += 1
        } else if type == 0o100000 {
            if info.st_nlink > 1, !seen.insert([UInt64(truncatingIfNeeded: info.st_dev), UInt64(info.st_ino)]).inserted {
                continue
            }
            entries += 1
            bytes += UInt64(info.st_blocks) * 512
        }
    }
    return (bytes, entries)
}

extension FileTree {
    /// One line per reachable entry, depth first, children in tree order:
    /// `relative/path size descendants flags`.
    func dump() -> [String] {
        var lines: [String] = []
        func visit(_ id: NodeID, _ prefix: String) {
            for child in children(id) {
                let path = prefix + name(child)
                lines.append("\(path) \(size(child)) \(descendantCount(child)) \(flags(child).rawValue)")
                visit(child, path + "/")
            }
        }
        lines.append("/ \(size(root)) \(descendantCount(root))")
        visit(root, "")
        return lines
    }

    /// Checks structural invariants: sizes and counts add up, children sorted, parents right.
    func checkInvariants() -> [String] {
        var problems: [String] = []
        func visit(_ id: NodeID) -> (UInt64, Int) {
            let kids = Array(children(id))
            var size: UInt64 = 0
            var count = 0
            var previous: NodeID?
            for kid in kids {
                if parent(kid) != id { problems.append("parent of \(path(kid))") }
                if let previous, !FileTree.ordered(previous, before: kid, in: self) {
                    problems.append("order under \(path(id))")
                }
                previous = kid
                if isDirectory(kid) {
                    let (s, c) = visit(kid)
                    if s != self.size(kid) { problems.append("size of \(path(kid)): \(self.size(kid)) vs \(s)") }
                    if c != descendantCount(kid) { problems.append("count of \(path(kid))") }
                }
                size += self.size(kid)
                count += 1 + descendantCount(kid)
            }
            return (size, count)
        }
        let (s, c) = visit(root)
        if s != size(root) { problems.append("root size \(size(root)) vs \(s)") }
        if c != descendantCount(root) { problems.append("root count \(descendantCount(root)) vs \(c)") }
        return problems
    }
}

/// The real path (macOS /tmp is a symlink to /private/tmp).
func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}
