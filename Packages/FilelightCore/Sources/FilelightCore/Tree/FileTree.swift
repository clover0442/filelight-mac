// SPDX-FileCopyrightText: 2003-2004 Max Howell <max.howell@methylblue.com>
// SPDX-FileCopyrightText: 2008-2009 Martin Sandsmark <martin.sandsmark@kde.org>
// SPDX-FileCopyrightText: 2017-2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Port of upstream Filelight's src/fileTree.h (File / Folder). Upstream keeps one heap object per
// entry (shared_ptr + QByteArray name). Here the whole tree lives in a few flat arrays so that a
// scan of millions of files costs ~32 bytes per entry plus the name bytes, and freeing a tree is
// a handful of deallocations instead of millions.

import Foundation

/// Stable identifier of an entry inside one ``FileTree``. Identifiers never change for the
/// lifetime of a tree, even when entries are removed or siblings are re-sorted.
public struct NodeID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let index: UInt32

    @inlinable
    public init(_ index: UInt32) { self.index = index }

    public static func < (lhs: NodeID, rhs: NodeID) -> Bool { lhs.index < rhs.index }
    public var description: String { "#\(index)" }
}

public struct NodeFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    /// The entry is a directory (upstream `Folder`).
    public static let directory = NodeFlags(rawValue: 1 << 0)
    /// The directory was not descended into because of the exclusion list or mount rules.
    public static let excluded = NodeFlags(rawValue: 1 << 1)
    /// The directory could not be listed (usually EACCES / EPERM).
    public static let unreadable = NodeFlags(rawValue: 1 << 2)
    /// A cloud placeholder (SF_DATALESS): the content is not stored locally.
    public static let dataless = NodeFlags(rawValue: 1 << 3)
    /// The entry was removed with ``FileTree/remove(_:)`` and is no longer reachable.
    public static let removed = NodeFlags(rawValue: 1 << 4)
    /// An APFS clone whose data another file in the scan shares and was counted for; counted as
    /// zero here, the way a second hard link is left out.
    public static let sharedClone = NodeFlags(rawValue: 1 << 5)
}

/// One arena record. Kept at 32 bytes; see `FileTreeLayoutTests`.
@usableFromInline
struct Node: Sendable {
    /// Bytes on disk. For directories: the sum of all descendants (the directory's own blocks
    /// are not counted, matching upstream).
    @usableFromInline var size: UInt64
    @usableFromInline var parent: UInt32
    /// Index into `childOrder` of the first child.
    @usableFromInline var firstChild: UInt32
    @usableFromInline var childCount: UInt32
    /// Number of entries below this one, files and folders (upstream `Folder::children()`).
    @usableFromInline var descendants: UInt32
    @usableFromInline var nameStart: UInt32
    @usableFromInline var nameLength: UInt16
    @usableFromInline var namePool: UInt8
    @usableFromInline var flags: NodeFlags

    @usableFromInline static let noParent = UInt32.max
}

/// The result of a scan: a directory tree with sizes, children sorted largest first.
public struct FileTree: Sendable {
    /// Absolute path of the root directory, without a trailing slash (except for "/").
    public let rootPath: String

    @usableFromInline var nodes: [Node]
    /// Children of node `n` are `childOrder[n.firstChild ..< n.firstChild + n.childCount]`.
    @usableFromInline var childOrder: [UInt32]
    /// Name storage. Several pools exist because each scan worker owns one; they are shared
    /// (copy-on-write) between a tree and the subtrees extracted from it.
    @usableFromInline var pools: [[UInt8]]

    init(rootPath: String, nodes: [Node], childOrder: [UInt32], pools: [[UInt8]]) {
        self.rootPath = FileTree.normalise(rootPath)
        self.nodes = nodes
        self.childOrder = childOrder
        self.pools = pools
    }

    public static let root = NodeID(0)
    public var root: NodeID { Self.root }

    /// Number of records in the arena, including removed ones.
    public var nodeCount: Int { nodes.count }

    /// Bytes held by the records, child index and name pools (pools may be shared with other
    /// trees made by ``subtree(_:)`` or grafting, so this can count shared storage).
    public var storageBytes: Int {
        nodes.count * MemoryLayout<Node>.stride + childOrder.count * MemoryLayout<UInt32>.stride
            + pools.reduce(0) { $0 + $1.count }
    }

    // MARK: Per-node accessors

    @inlinable public func size(_ id: NodeID) -> UInt64 { nodes[Int(id.index)].size }
    @inlinable public func flags(_ id: NodeID) -> NodeFlags { nodes[Int(id.index)].flags }
    @inlinable public func isDirectory(_ id: NodeID) -> Bool { nodes[Int(id.index)].flags.contains(.directory) }
    @inlinable public func isRemoved(_ id: NodeID) -> Bool { nodes[Int(id.index)].flags.contains(.removed) }
    /// Upstream `Folder::children()`: every file and folder below this entry.
    @inlinable public func descendantCount(_ id: NodeID) -> Int { Int(nodes[Int(id.index)].descendants) }
    @inlinable public func childCount(_ id: NodeID) -> Int { Int(nodes[Int(id.index)].childCount) }

    @inlinable public func parent(_ id: NodeID) -> NodeID? {
        let p = nodes[Int(id.index)].parent
        return p == Node.noParent ? nil : NodeID(p)
    }

    /// Children of `id`, largest first.
    @inlinable public func children(_ id: NodeID) -> Children {
        let node = nodes[Int(id.index)]
        return Children(order: childOrder, start: Int(node.firstChild), count: Int(node.childCount))
    }

    public struct Children: RandomAccessCollection, Sendable {
        @usableFromInline let order: [UInt32]
        @usableFromInline let start: Int
        public let count: Int

        @inlinable init(order: [UInt32], start: Int, count: Int) {
            self.order = order
            self.start = start
            self.count = count
        }

        public var startIndex: Int { 0 }
        public var endIndex: Int { count }
        @inlinable public subscript(position: Int) -> NodeID { NodeID(order[start + position]) }
    }

    /// The raw file-system name. The root's name is its full path.
    public func nameBytes(_ id: NodeID) -> ArraySlice<UInt8> {
        let node = nodes[Int(id.index)]
        if id == root { return ArraySlice(Array(rootPath.utf8)) }
        let start = Int(node.nameStart)
        return pools[Int(node.namePool)][start ..< start + Int(node.nameLength)]
    }

    /// Display name. Invalid UTF-8 is replaced, so use ``pathBytes(_:)`` / ``url(_:)`` for I/O.
    public func name(_ id: NodeID) -> String {
        String(decoding: nameBytes(id), as: UTF8.self)
    }

    /// Ancestors of `id`, nearest first, ending with the root. Empty for the root.
    public func ancestors(_ id: NodeID) -> [NodeID] {
        var result: [NodeID] = []
        var current = id
        while let p = parent(current) {
            result.append(p)
            current = p
        }
        return result
    }

    public func depth(_ id: NodeID) -> Int { ancestors(id).count }

    public func isAncestor(_ ancestor: NodeID, of id: NodeID) -> Bool {
        var current = id
        while let p = parent(current) {
            if p == ancestor { return true }
            current = p
        }
        return false
    }

    /// Absolute path as raw bytes, suitable for system calls.
    public func pathBytes(_ id: NodeID) -> [UInt8] {
        var components: [ArraySlice<UInt8>] = []
        var current = id
        while current != root {
            components.append(nameBytes(current))
            guard let p = parent(current) else { break }
            current = p
        }
        var bytes = Array(rootPath.utf8)
        for component in components.reversed() {
            if bytes.last != UInt8(ascii: "/") { bytes.append(UInt8(ascii: "/")) }
            bytes.append(contentsOf: component)
        }
        return bytes
    }

    /// Absolute path for display.
    public func path(_ id: NodeID) -> String {
        String(decoding: pathBytes(id), as: UTF8.self)
    }

    public func url(_ id: NodeID) -> URL {
        let bytes = pathBytes(id)
        let directory = isDirectory(id)
        return bytes.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { chars in
                // Not NUL-terminated: copy into a terminated buffer.
                var terminated = Array(chars)
                terminated.append(0)
                return URL(fileURLWithFileSystemRepresentation: terminated, isDirectory: directory, relativeTo: nil)
            }
        }
    }

    /// Finds the entry for an absolute path inside this tree.
    public func node(atPath path: String) -> NodeID? {
        let target = FileTree.normalise(path)
        if target == rootPath { return root }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard target.hasPrefix(prefix) else { return nil }
        let relative = target.dropFirst(prefix.count)
        var current = root
        for component in relative.split(separator: "/", omittingEmptySubsequences: true) {
            let wanted = Array(component.utf8)
            guard let next = children(current).first(where: { nameBytes($0).elementsEqual(wanted) }) else {
                return nil
            }
            current = next
        }
        return current
    }

    // MARK: Mutation

    /// Removes an entry (after it was deleted or moved to the Trash) and updates the sizes and
    /// counts of every ancestor, re-sorting each ancestor's children. Port of `Folder::remove`.
    /// - Returns: `false` if `id` is the root or was already removed.
    @discardableResult
    public mutating func remove(_ id: NodeID) -> Bool {
        guard id != root, !isRemoved(id), let parentID = parent(id) else { return false }
        let removedSize = nodes[Int(id.index)].size
        let removedCount = 1 + nodes[Int(id.index)].descendants

        // Take it out of the parent's child range: move it to the end and shrink the range.
        let p = Int(parentID.index)
        let start = Int(nodes[p].firstChild)
        let count = Int(nodes[p].childCount)
        guard let position = (start ..< start + count).first(where: { childOrder[$0] == id.index }) else {
            return false
        }
        childOrder.remove(at: position)
        childOrder.insert(id.index, at: start + count - 1)
        nodes[p].childCount -= 1
        nodes[Int(id.index)].flags.insert(.removed)

        var ancestor: NodeID? = parentID
        var changedChild = id
        while let a = ancestor {
            let i = Int(a.index)
            nodes[i].size -= removedSize
            nodes[i].descendants -= removedCount
            if changedChild != id {
                reposition(child: changedChild, in: a)
            }
            changedChild = a
            ancestor = parent(a)
        }
        return true
    }

    /// Moves a child whose size shrank to its sorted position (largest first).
    private mutating func reposition(child: NodeID, in parentID: NodeID) {
        let start = Int(nodes[Int(parentID.index)].firstChild)
        let end = start + Int(nodes[Int(parentID.index)].childCount)
        guard var position = (start ..< end).first(where: { childOrder[$0] == child.index }) else { return }
        while position + 1 < end, Self.ordered(NodeID(childOrder[position + 1]), before: child, in: self) {
            childOrder.swapAt(position, position + 1)
            position += 1
        }
    }

    /// Sort order used everywhere: size descending, then name ascending for determinism.
    static func ordered(_ a: NodeID, before b: NodeID, in tree: FileTree) -> Bool {
        let sa = tree.size(a), sb = tree.size(b)
        if sa != sb { return sa > sb }
        return tree.nameBytes(a).lexicographicallyPrecedes(tree.nameBytes(b))
    }

    // MARK: Subtrees

    /// A detached copy of the subtree rooted at `id`, with that entry as the new root
    /// (upstream `Folder::duplicate`). Name storage is shared, so this only copies records.
    public func subtree(_ id: NodeID) -> FileTree {
        var newNodes: [Node] = []
        var newOrder: [UInt32] = []
        newNodes.reserveCapacity(Int(nodes[Int(id.index)].descendants) + 1)
        newOrder.reserveCapacity(Int(nodes[Int(id.index)].descendants))

        var rootNode = nodes[Int(id.index)]
        rootNode.parent = Node.noParent
        rootNode.nameStart = 0
        rootNode.nameLength = 0
        rootNode.namePool = 0
        newNodes.append(rootNode)

        // Breadth-first copy: (old id, new index)
        var queue: [(NodeID, UInt32)] = [(id, 0)]
        var head = 0
        while head < queue.count {
            let (oldID, newIndex) = queue[head]
            head += 1
            let kids = children(oldID)
            newNodes[Int(newIndex)].firstChild = UInt32(newOrder.count)
            newNodes[Int(newIndex)].childCount = UInt32(kids.count)
            for kid in kids {
                var copy = nodes[Int(kid.index)]
                copy.parent = newIndex
                copy.firstChild = 0
                copy.childCount = 0
                let kidIndex = UInt32(newNodes.count)
                newNodes.append(copy)
                newOrder.append(kidIndex)
                if nodes[Int(kid.index)].childCount > 0 {
                    queue.append((kid, kidIndex))
                }
            }
        }
        return FileTree(rootPath: path(id), nodes: newNodes, childOrder: newOrder, pools: pools)
    }

    // MARK: Helpers

    /// Strips trailing slashes (keeping "/").
    public static func normalise(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result.isEmpty ? "/" : result
    }
}
