// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Port of upstream autotests/localListerTest.cpp plus checks for the port's own behaviour.

import Foundation
import Testing
@testable import FilelightCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Suite struct ScanEngineTests {
    /// Upstream LocalListerTest::testRun. Upstream asserted 3 children; its Folder counted the
    /// two `.keep` files below too, which is what `descendantCount` reports (5).
    @Test func scanIteratorTree() async throws {
        let tree = try TemporaryDirectory.iteratorTree()
        let root = realPath(tree.path)
        let result = try await ScanEngine.scan(path: root)
        let scanned = result.tree
        #expect(scanned.rootPath == root)
        #expect(scanned.childCount(scanned.root) == 3)
        #expect(scanned.descendantCount(scanned.root) == 5)
        #expect(scanned.size(scanned.root) == allocatedSize(root + "/bar"))
        #expect(result.unreadable.isEmpty)
        #expect(scanned.checkInvariants().isEmpty)
        let names = Set(scanned.children(scanned.root).map { scanned.name($0) })
        #expect(names.contains("Con 자백") && names.contains("foo"))
        #expect(names.contains("bar") != names.contains("link")) // exactly one of the two links
    }

    @Test func hardLinksInDifferentFoldersCountOnce() async throws {
        let tree = try TemporaryDirectory()
        try tree.file("a/original", bytes: 100_000)
        try tree.directory("b")
        try tree.hardLink("b/second", to: "a/original")
        try tree.hardLink("b/third", to: "a/original")
        let result = try await ScanEngine.scan(path: realPath(tree.path))
        #expect(result.tree.size(result.tree.root) == allocatedSize(tree.path + "/a/original"))
        #expect(result.tree.descendantCount(result.tree.root) == 3) // a, b, one file
    }

    @Test func matchesIndependentOracle() async throws {
        let tree = try TemporaryDirectory()
        var generator = SystemRandomNumberGenerator()
        for i in 0 ..< 1500 {
            let depth = Int.random(in: 0 ... 4, using: &generator)
            let folders = (0 ..< depth).map { _ in "d\(Int.random(in: 0 ..< 6, using: &generator))" }
            let path = (folders + ["f\(i)"]).joined(separator: "/")
            try tree.file(path, bytes: Int.random(in: 0 ..< 20_000, using: &generator))
        }
        try tree.file("anchor", bytes: 12_345)
        try tree.directory("d0")
        try tree.hardLink("d0/dup", to: "anchor")
        try tree.symlink("loop", to: tree.path)
        let root = realPath(tree.path)
        let oracle = oracleTotal(root)

        for threads in [1, 3, 8] {
            let result = try await ScanEngine.scan(path: root, options: ScanOptions(threadCount: threads))
            #expect(result.tree.size(result.tree.root) == oracle.bytes, "threads \(threads)")
            #expect(result.tree.descendantCount(result.tree.root) == oracle.entries, "threads \(threads)")
            #expect(result.tree.checkInvariants().isEmpty, "threads \(threads)")
        }
        let one = try await ScanEngine.scan(path: root, options: ScanOptions(threadCount: 1))
        let many = try await ScanEngine.scan(path: root, options: ScanOptions(threadCount: 8))
        // Which of two hard links is kept depends on timing, so compare without those names.
        let strip: (String) -> Bool = { !$0.hasPrefix("anchor ") && !$0.hasPrefix("d0") && !$0.hasPrefix("/ ") }
        #expect(one.tree.dump().filter(strip) == many.tree.dump().filter(strip))
    }

    #if canImport(Darwin)
    @Test func bulkAndPOSIXScansAgree() async throws {
        let tree = try TemporaryDirectory.iteratorTree()
        for i in 0 ..< 400 { try tree.file("x/y\(i % 7)/f\(i)", bytes: i * 13) }
        let root = realPath(tree.path)
        let posix = try await ScanEngine.scan(path: root, options: ScanOptions(threadCount: 1, lister: .posix))
        let bulk = try await ScanEngine.scan(path: root, options: ScanOptions(threadCount: 1, lister: .bulkAttributes))
        #expect(posix.tree.dump() == bulk.tree.dump())
    }
    #endif

    #if canImport(Darwin)
    /// Spike (b): unmodified APFS clones share a clone group and count once, like hard links,
    /// but stay in the tree. A clone that has been written to gets its own group and counts in
    /// full (the blocks it still shares can't be attributed).
    @Test func unmodifiedClonesCountOnce() async throws {
        let tree = try TemporaryDirectory()
        try tree.file("a/original", bytes: 300_000)
        try tree.directory("b")
        guard clonefile(tree.path + "/a/original", tree.path + "/b/clone", 0) == 0,
              clonefile(tree.path + "/a/original", tree.path + "/b/edited", 0) == 0 else {
            return // not APFS; CI's temporary directory is
        }
        let edited = try #require(FileHandle(forWritingAtPath: tree.path + "/b/edited"))
        try edited.write(contentsOf: Data(repeating: 0xA5, count: 8192))
        try edited.close()
        let root = realPath(tree.path)

        for threads in [1, 4] {
            let result = try await ScanEngine.scan(path: root, options: ScanOptions(threadCount: threads))
            let scanned = result.tree
            #expect(scanned.size(scanned.root) == allocatedSize(root + "/a/original") + allocatedSize(root + "/b/edited"),
                    "threads \(threads)")
            #expect(scanned.descendantCount(scanned.root) == 5, "threads \(threads)") // a, b and three files
            var flagged: [String] = []
            for folder in scanned.children(scanned.root) {
                for file in scanned.children(folder) where scanned.flags(file).contains(.sharedClone) {
                    #expect(scanned.size(file) == 0)
                    flagged.append(scanned.name(file))
                }
            }
            // Which of the two unmodified copies is counted depends on timing.
            #expect(flagged == ["original"] || flagged == ["clone"], "threads \(threads): \(flagged)")
            #expect(scanned.checkInvariants().isEmpty)
        }
    }
    #endif

    @Test func skipPathsBecomeEmptyExcludedFolders() async throws {
        let tree = try TemporaryDirectory()
        try tree.file("keep/a", bytes: 5000)
        try tree.file("skip/b", bytes: 5000)
        let root = realPath(tree.path)
        let result = try await ScanEngine.scan(path: root, options: ScanOptions(skipPaths: [root + "/skip/"]))
        let scanned = result.tree
        let skip = try #require(scanned.node(atPath: root + "/skip"))
        #expect(scanned.flags(skip).contains(.excluded))
        #expect(scanned.size(skip) == 0)
        #expect(scanned.children(skip).isEmpty)
        #expect(scanned.size(scanned.root) == allocatedSize(root + "/keep/a"))
    }

    @Test func unreadableFoldersAreReported() async throws {
        guard geteuid() != 0 else { return } // root ignores permissions
        let tree = try TemporaryDirectory()
        try tree.file("locked/secret", bytes: 5000)
        let root = realPath(tree.path)
        chmod(root + "/locked", 0)
        let result = try await ScanEngine.scan(path: root)
        let locked = try #require(result.tree.node(atPath: root + "/locked"))
        #expect(result.tree.flags(locked).contains(.unreadable))
        #expect(result.unreadable.map(\.path) == [root + "/locked"])
        #expect(result.unreadable.first?.isPermissionProblem == true)
    }

    /// Upstream DirectoryEntryListingTest::testBadPath, at scan level.
    @Test func missingRootThrows() async {
        await #expect(throws: ScanError.rootUnreadable(path: "/tmp/filelight-does-not-exist", errorCode: ENOENT)) {
            try await ScanEngine.scan(path: "/tmp/filelight-does-not-exist")
        }
    }

    @Test func graftedTreesMatchAFreshScan() async throws {
        let tree = try TemporaryDirectory()
        for i in 0 ..< 200 { try tree.file("big/sub\(i % 5)/f\(i)", bytes: 1000 + i) }
        try tree.file("other/g", bytes: 4096)
        try tree.file("top", bytes: 10)
        let root = realPath(tree.path)

        let fresh = try await ScanEngine.scan(path: root)
        let big = try await ScanEngine.scan(path: root + "/big")
        let sub = try await ScanEngine.scan(path: root + "/other")
        let grafted = try await ScanEngine.scan(path: root, options: ScanOptions(reusableTrees: [big.tree, sub.tree]))
        #expect(grafted.tree.dump() == fresh.tree.dump())
        #expect(grafted.tree.checkInvariants().isEmpty)
    }

    @Test func cancellationEndsTheScan() async throws {
        let tree = try TemporaryDirectory()
        for i in 0 ..< 3000 { try tree.directory("d\(i % 60)/e\(i)") }
        let operation = ScanEngine.start(path: realPath(tree.path), options: ScanOptions(threadCount: 2))
        operation.cancel()
        do {
            _ = try await operation.result()
            // The scan may legitimately win the race on a fast machine.
        } catch let error as ScanError {
            #expect(error == .cancelled)
        }
        #expect(operation.isCancelled)
    }

    @Test func progressReportsTotals() async throws {
        let tree = try TemporaryDirectory.iteratorTree()
        let operation = ScanEngine.start(path: realPath(tree.path))
        let result = try await operation.result()
        let progress = operation.progress()
        #expect(progress.files == result.tree.descendantCount(result.tree.root))
        #expect(progress.bytes == result.tree.size(result.tree.root))
        #expect(progress.directories == 3)
    }
}
