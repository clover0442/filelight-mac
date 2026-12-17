// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Ports of upstream autotests/directoryEntryListingTest.cpp.

import Foundation
import Testing
@testable import FilelightCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct Listed: Equatable, CustomStringConvertible {
    var name: String
    var entry: ListedEntry
    var description: String { "\(name) \(entry.kind) \(entry.allocatedSize) links:\(entry.linkCount)" }
}

func listAll(_ lister: any DirectoryLister, _ path: String) -> (Int32, [Listed]) {
    var result: [Listed] = []
    let error = lister.list(path: path) { name, entry in
        result.append(Listed(name: String(decoding: name, as: UTF8.self), entry: entry))
        return true
    }
    return (error, result.sorted { $0.name < $1.name })
}

/// Every lister available on this platform.
func allListers() -> [(String, any DirectoryLister)] {
    var listers: [(String, any DirectoryLister)] = [("posix", POSIXLister())]
    #if canImport(Darwin)
    listers.append(("bulk", BulkAttributeLister()))
    #endif
    return listers
}

@Suite struct ListerTests {
    /// Upstream DirectoryEntryListingTest::testIterate.
    @Test func iterate() throws {
        let tree = try TemporaryDirectory.iteratorTree()
        for (label, lister) in allListers() {
            let (error, entries) = listAll(lister, tree.path)
            #expect(error == 0, "\(label)")
            #expect(entries.map(\.name) == ["Con 자백", "bar", "foo", "link", "symlink"], "\(label)")
            let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0.entry) })

            #expect(byName["Con 자백"]?.kind == .directory, "\(label)")
            #expect(byName["foo"]?.kind == .directory, "\(label)")
            #expect(byName["symlink"]?.kind == .skip, "\(label)")

            let bar = try #require(byName["bar"])
            let link = try #require(byName["link"])
            #expect(bar.kind == .file, "\(label)")
            #expect(link.kind == .file, "\(label)")
            #expect(bar.allocatedSize == allocatedSize(tree.path + "/bar"), "\(label)")
            #expect(bar.allocatedSize >= 7681, "\(label)")
            // Same inode, two links: the scanner counts it once.
            #expect(bar.inode == link.inode, "\(label)")
            #expect(bar.device == link.device, "\(label)")
            #expect(bar.linkCount == 2, "\(label)")
        }
    }

    /// Upstream testIterateInsideUnicode.
    @Test func iterateInsideUnicode() throws {
        let tree = try TemporaryDirectory.iteratorTree()
        for (label, lister) in allListers() {
            let (error, entries) = listAll(lister, tree.path + "/Con 자백")
            #expect(error == 0, "\(label)")
            #expect(entries.map(\.name) == [".keep"], "\(label)")
        }
    }

    /// Upstream testBadPath.
    @Test func badPath() {
        for (label, lister) in allListers() {
            let (error, entries) = listAll(lister, "/tmp/filelighttest1312312312313123123123")
            #expect(error == ENOENT, "\(label)")
            #expect(entries.isEmpty, "\(label)")
        }
    }

    /// Upstream testSparseFile: a 1 KiB hole allocates nothing.
    @Test func sparseFile() throws {
        let tree = try TemporaryDirectory()
        try tree.sparseFile("foo", length: 1024)
        for (label, lister) in allListers() {
            let (_, entries) = listAll(lister, tree.path)
            #expect(entries.map(\.name) == ["foo"], "\(label)")
            #expect(entries.first?.entry.allocatedSize == 0, "\(label)")
        }
    }

    @Test func stopsWhenAsked() throws {
        let tree = try TemporaryDirectory()
        for i in 0 ..< 50 { try tree.file("f\(i)", bytes: 1) }
        for (label, lister) in allListers() {
            var seen = 0
            let error = lister.list(path: tree.path) { _, _ in
                seen += 1
                return seen < 3
            }
            #expect(error == 0, "\(label)")
            #expect(seen == 3, "\(label)")
        }
    }

    #if canImport(Darwin)
    /// The bulk lister must agree with the POSIX reference on every field.
    @Test func bulkMatchesPOSIX() throws {
        let tree = try TemporaryDirectory.iteratorTree()
        for i in 0 ..< 300 { try tree.file("many/file-\(i)", bytes: i * 97) }
        try tree.sparseFile("many/sparse", length: 1 << 20)
        try tree.directory("many/sub")
        for path in [tree.path, tree.path + "/many", tree.path + "/Con 자백"] {
            let (posixError, posix) = listAll(POSIXLister(), path)
            let (bulkError, listed) = listAll(BulkAttributeLister(), path)
            #expect(posixError == 0 && bulkError == 0)
            // Only the bulk lister knows about clones; none of these files is one.
            #expect(listed.allSatisfy { $0.entry.kind != .file || $0.entry.cloneCount <= 1 })
            let bulk = listed.map { item in
                var item = item
                item.entry.cloneID = 0
                item.entry.cloneCount = 0
                return item
            }
            #expect(posix.map(\.name) == bulk.map(\.name))
            let differences = zip(posix, bulk).filter { $0 != $1 }.prefix(5).map { "\($0) / \($1)" }
            #expect(differences.isEmpty, "posix / bulk: \(differences.joined(separator: "; "))")
        }
    }
    #endif
}
