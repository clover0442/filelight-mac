// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

/// Writes a ``FileTree`` arena breadth first: every directory's children are appended as one
/// contiguous, already-sorted group.
struct ArenaBuilder {
    private(set) var nodes: [Node] = []
    private(set) var childOrder: [UInt32] = []
    var pools: [[UInt8]]

    init(rootSize: UInt64, rootDescendants: UInt32, rootFlags: NodeFlags, pools: [[UInt8]], capacity: Int = 0) {
        self.pools = pools
        nodes.reserveCapacity(capacity)
        childOrder.reserveCapacity(capacity)
        nodes.append(Node(size: rootSize, parent: Node.noParent, firstChild: 0, childCount: 0,
                          descendants: rootDescendants, nameStart: 0, nameLength: 0, namePool: 0,
                          flags: rootFlags.union(.directory)))
    }

    /// A child record before it is placed. Only size, descendants, name and flags are used.
    struct Pending {
        var size: UInt64
        var descendants: UInt32
        var nameStart: UInt32
        var nameLength: UInt16
        var namePool: UInt8
        var flags: NodeFlags
    }

    /// Sorts `children` (size descending, then name) and appends them under `parent`.
    /// - Returns: the arena index of each child, in the order of the *input* array.
    @discardableResult
    mutating func appendChildren(of parent: UInt32, _ children: [Pending]) -> [UInt32] {
        let order = children.indices.sorted { a, b in
            let ca = children[a], cb = children[b]
            if ca.size != cb.size { return ca.size > cb.size }
            return name(ca).lexicographicallyPrecedes(name(cb))
        }
        nodes[Int(parent)].firstChild = UInt32(childOrder.count)
        nodes[Int(parent)].childCount = UInt32(children.count)
        var placed = [UInt32](repeating: 0, count: children.count)
        for inputIndex in order {
            let child = children[inputIndex]
            let index = UInt32(nodes.count)
            nodes.append(Node(size: child.size, parent: parent, firstChild: UInt32(childOrder.count), childCount: 0,
                              descendants: child.descendants, nameStart: child.nameStart,
                              nameLength: child.nameLength, namePool: child.namePool, flags: child.flags))
            childOrder.append(index)
            placed[inputIndex] = index
        }
        return placed
    }

    private func name(_ pending: Pending) -> ArraySlice<UInt8> {
        let start = Int(pending.nameStart)
        return pools[Int(pending.namePool)][start ..< start + Int(pending.nameLength)]
    }

    func finish(rootPath: String) -> FileTree {
        FileTree(rootPath: rootPath, nodes: nodes, childOrder: childOrder, pools: pools)
    }
}

/// A convenient way to describe a tree by hand (tests, previews, the layout reference fixtures).
public indirect enum TreeEntry: Sendable, Equatable {
    case file(String, size: UInt64, flags: NodeFlags = [])
    case folder(String, [TreeEntry], flags: NodeFlags = [])
}

extension FileTree {
    /// Builds a tree from a literal description, mirroring upstream's `Folder::append` semantics:
    /// a folder's size is the sum of its descendants and its descendant count includes every
    /// file and folder below it.
    public init(rootPath: String, entries: [TreeEntry], rootFlags: NodeFlags = []) {
        var pool: [UInt8] = []

        struct Measured {
            var size: UInt64
            var descendants: UInt32
            var nameStart: UInt32
            var nameLength: UInt16
            var flags: NodeFlags
            var children: [Measured]
        }

        func measure(_ entry: TreeEntry) -> Measured {
            switch entry {
            case let .file(name, size, flags):
                let start = UInt32(pool.count)
                pool.append(contentsOf: name.utf8)
                return Measured(size: size, descendants: 0, nameStart: start,
                                nameLength: UInt16(name.utf8.count), flags: flags.subtracting(.directory), children: [])
            case let .folder(name, entries, flags):
                let start = UInt32(pool.count)
                pool.append(contentsOf: name.utf8)
                let kids = entries.map(measure)
                let size = kids.reduce(UInt64(0)) { $0 + $1.size }
                let descendants = kids.reduce(UInt32(0)) { $0 + 1 + $1.descendants }
                return Measured(size: size, descendants: descendants, nameStart: start,
                                nameLength: UInt16(name.utf8.count), flags: flags.union(.directory), children: kids)
            }
        }

        let top = entries.map(measure)
        var builder = ArenaBuilder(
            rootSize: top.reduce(0) { $0 + $1.size },
            rootDescendants: top.reduce(0) { $0 + 1 + $1.descendants },
            rootFlags: rootFlags,
            pools: [pool]
        )
        var queue: [(UInt32, [Measured])] = [(0, top)]
        var head = 0
        while head < queue.count {
            let (parent, kids) = queue[head]
            head += 1
            let placed = builder.appendChildren(of: parent, kids.map {
                ArenaBuilder.Pending(size: $0.size, descendants: $0.descendants, nameStart: $0.nameStart,
                                     nameLength: $0.nameLength, namePool: 0, flags: $0.flags)
            })
            for (i, kid) in kids.enumerated() where !kid.children.isEmpty {
                queue.append((placed[i], kid.children))
            }
        }
        self = builder.finish(rootPath: rootPath)
    }
}
