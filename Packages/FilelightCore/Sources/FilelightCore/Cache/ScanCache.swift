// SPDX-FileCopyrightText: 2003-2004 Max Howell <max.howell@methylblue.com>
// SPDX-FileCopyrightText: 2008-2009 Martin Sandsmark <martin.sandsmark@kde.org>
// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Port of the cache half of upstream src/scan.cpp (ScanManager::start, invalidateCacheFor,
// emptyCache, cacheTree). Shared by all windows.

public actor ScanCache {
    public enum Lookup: Sendable {
        /// A cached tree already covers the path (upstream "cache (a) hit").
        case hit(tree: FileTree, node: NodeID)
        /// A scan is needed. `reusable` are cached trees for folders inside the path; they were
        /// taken out of the cache and should be grafted into the scan (upstream "cache (b) hit").
        case miss(reusable: [FileTree])
    }

    private var trees: [FileTree] = []
    private let maximumNodes: Int

    /// - Parameter maximumNodes: the oldest trees are dropped when the total number of
    ///   records goes above this. Upstream kept everything until the next rescan.
    public init(maximumNodes: Int = 40_000_000) {
        self.maximumNodes = maximumNodes
    }

    public var cachedRootPaths: [String] { trees.map(\.rootPath) }

    public func lookup(path: String) -> Lookup {
        let target = FileTree.normalise(path)
        var reusable: [FileTree] = []
        var index = 0
        while index < trees.count {
            let tree = trees[index]
            if Self.path(target, isInsideOrEqualTo: tree.rootPath) {
                if let node = tree.node(atPath: target), tree.isDirectory(node) {
                    return .hit(tree: tree, node: node)
                }
                // Upstream: "Didn't find path in the cache!" -> drop it and do a full scan.
                trees.remove(at: index)
                return .miss(reusable: [])
            }
            if Self.path(tree.rootPath, isInsideOrEqualTo: target) {
                reusable.append(tree)
                trees.remove(at: index)
                continue
            }
            index += 1
        }
        return .miss(reusable: reusable)
    }

    /// Stores a completed tree, replacing any cached tree with the same root.
    public func store(_ tree: FileTree) {
        trees.removeAll { $0.rootPath == tree.rootPath }
        trees.append(tree)
        var total = trees.reduce(0) { $0 + $1.nodeCount }
        while total > maximumNodes, trees.count > 1 {
            total -= trees.removeFirst().nodeCount
        }
    }

    /// Drops entries that were deleted or moved to the Trash from every cached tree. A cached
    /// tree whose root was removed is dropped entirely.
    public func removeEntries(atPaths paths: [String]) {
        let targets = paths.map(FileTree.normalise)
        trees.removeAll { tree in targets.contains { Self.path(tree.rootPath, isInsideOrEqualTo: $0) } }
        for index in trees.indices {
            for path in targets {
                if let node = trees[index].node(atPath: path) {
                    trees[index].remove(node)
                }
            }
        }
    }

    /// Upstream `emptyCache()`, used by Rescan.
    public func removeAll() {
        trees.removeAll()
    }

    /// Forgets everything under `path` while keeping the rest of any tree that contains it, so
    /// that rescanning re-lists only `path` and the folders leading to it (upstream
    /// `invalidateCacheFor`, which only handled the first path component).
    public func invalidate(path: String) {
        let target = FileTree.normalise(path)
        var additions: [FileTree] = []
        trees.removeAll { tree in
            if Self.path(tree.rootPath, isInsideOrEqualTo: target) {
                return true // the cached tree is the invalidated folder or inside it
            }
            guard Self.path(target, isInsideOrEqualTo: tree.rootPath) else { return false }
            guard let node = tree.node(atPath: target) else { return true }
            let ancestors = tree.ancestors(node)
            let onPath = Set(ancestors + [node])
            for ancestor in ancestors {
                for child in tree.children(ancestor)
                    where tree.isDirectory(child) && !onPath.contains(child) && tree.childCount(child) > 0
                    && !tree.flags(child).contains(.excluded) {
                    additions.append(tree.subtree(child))
                }
            }
            return true
        }
        trees.append(contentsOf: additions)
    }

    static func path(_ path: String, isInsideOrEqualTo ancestor: String) -> Bool {
        if path == ancestor { return true }
        return ancestor == "/" ? path.hasPrefix("/") : path.hasPrefix(ancestor + "/")
    }
}
