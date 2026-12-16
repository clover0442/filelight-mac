// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Port of upstream autotests/scanManagerTest.cpp plus the cache rules from scan.cpp.

import Testing
@testable import FilelightCore

@Suite struct ScanCacheTests {
    let usr = FileTree(rootPath: "/usr", entries: [
        .folder("local", [.folder("bin", [.file("tool", size: 100)]), .file("README", size: 5)]),
        .folder("include", [.file("stdio.h", size: 40)]),
        .folder("share", [.folder("doc", [.file("guide", size: 70)])]),
    ])

    @Test func hitForTheRootAndForSubfolders() async throws {
        let cache = ScanCache()
        await cache.store(usr)
        guard case let .hit(tree, node) = await cache.lookup(path: "/usr/local/") else {
            Issue.record("expected a hit"); return
        }
        #expect(tree.path(node) == "/usr/local")
        guard case let .hit(_, rootNode) = await cache.lookup(path: "/usr") else {
            Issue.record("expected a hit"); return
        }
        #expect(rootNode == tree.root)
    }

    @Test func missingSubfolderDropsTheTree() async {
        let cache = ScanCache()
        await cache.store(usr)
        guard case let .miss(reusable) = await cache.lookup(path: "/usr/missing") else {
            Issue.record("expected a miss"); return
        }
        #expect(reusable.isEmpty)
        #expect(await cache.cachedRootPaths.isEmpty)
    }

    @Test func parentScanReusesCachedChildren() async {
        let cache = ScanCache()
        await cache.store(usr.subtree(usr.node(atPath: "/usr/local")!))
        await cache.store(usr.subtree(usr.node(atPath: "/usr/include")!))
        await cache.store(FileTree(rootPath: "/opt", entries: []))
        guard case let .miss(reusable) = await cache.lookup(path: "/usr") else {
            Issue.record("expected a miss"); return
        }
        #expect(Set(reusable.map(\.rootPath)) == ["/usr/local", "/usr/include"])
        #expect(await cache.cachedRootPaths == ["/opt"])
    }

    @Test func storeReplacesTheSameRoot() async {
        let cache = ScanCache()
        await cache.store(usr)
        var smaller = usr
        smaller.remove(smaller.node(atPath: "/usr/share")!)
        await cache.store(smaller)
        #expect(await cache.cachedRootPaths == ["/usr"])
        guard case let .hit(tree, _) = await cache.lookup(path: "/usr") else {
            Issue.record("expected a hit"); return
        }
        #expect(tree.size(tree.root) == 145)
    }

    /// Invalidating /usr/local/bin keeps every other folder of the tree for reuse.
    @Test func invalidateKeepsSiblingsAlongThePath() async {
        let cache = ScanCache()
        await cache.store(usr)
        await cache.invalidate(path: "/usr/local/bin")
        #expect(Set(await cache.cachedRootPaths) == ["/usr/include", "/usr/share"])

        await cache.store(FileTree(rootPath: "/usr/local/bin/x", entries: []))
        await cache.invalidate(path: "/usr/local")
        #expect(!(await cache.cachedRootPaths.contains("/usr/local/bin/x")))
    }

    @Test func evictsOldestWhenFull() async {
        let cache = ScanCache(maximumNodes: 14)
        await cache.store(usr) // 10 records
        await cache.store(FileTree(rootPath: "/opt", entries: [.file("a", size: 1), .file("b", size: 1)]))
        await cache.store(FileTree(rootPath: "/srv", entries: [.file("c", size: 1)]))
        #expect(await cache.cachedRootPaths == ["/opt", "/srv"])
    }

    /// Upstream ScanManagerTest::testRun: scan, rescan from cache, invalidate, rescan.
    @Test func scanRescanInvalidateRescan() async throws {
        let directory = try TemporaryDirectory.iteratorTree()
        let root = realPath(directory.path)
        let cache = ScanCache()

        let first = try await ScanEngine.scan(path: root)
        await cache.store(first.tree)
        guard case .hit = await cache.lookup(path: root) else { Issue.record("expected a hit"); return }

        await cache.invalidate(path: root + "/foo")
        guard case let .miss(reusable) = await cache.lookup(path: root) else { Issue.record("expected a miss"); return }
        let again = try await ScanEngine.scan(path: root, options: ScanOptions(reusableTrees: reusable))
        #expect(again.tree.size(again.tree.root) == first.tree.size(first.tree.root))
        #expect(again.tree.descendantCount(again.tree.root) == first.tree.descendantCount(first.tree.root))
    }
    @Test func removedEntriesLeaveEveryCachedTree() async throws {
        let cache = ScanCache()
        await cache.store(usr)
        await cache.store(FileTree(rootPath: "/opt", entries: [.file("x", size: 1)]))
        await cache.removeEntries(atPaths: ["/usr/local/bin/tool", "/opt"])
        #expect(await cache.cachedRootPaths == ["/usr"])
        guard case let .hit(tree, node) = await cache.lookup(path: "/usr/local") else {
            Issue.record("expected a hit"); return
        }
        #expect(tree.size(node) == 5)
        #expect(tree.size(tree.root) == 115)
        #expect(tree.node(atPath: "/usr/local/bin/tool") == nil)
    }
}
