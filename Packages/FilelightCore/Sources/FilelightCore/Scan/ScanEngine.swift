// SPDX-FileCopyrightText: 2003-2004 Max Howell <max.howell@methylblue.com>
// SPDX-FileCopyrightText: 2008-2009 Martin Sandsmark <martin.sandsmark@kde.org>
// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Port of upstream src/localLister.cpp. Differences, all deliberate:
// - Workers are plain OS threads pulling directories from a shared stack. Listing makes blocking
//   system calls, which must not run on Swift's cooperative thread pool. Upstream recursed with
//   QThreadPool::tryStart and fell back to scanning inline.
// - Hard links are de-duplicated across the whole scan. Upstream's set lived in each directory's
//   walker, so links in different folders were counted twice.
// - Results go into per-worker arenas and are assembled into one FileTree at the end.

import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct ScanOptions: Sendable {
    /// Absolute paths not to descend into (exclusions and mount points, see ``ScanPlanner``).
    /// They appear in the tree as empty folders flagged ``NodeFlags/excluded``.
    public var skipPaths: Set<String>
    /// Completed trees for folders inside the scanned path; they are grafted in instead of
    /// being listed again (upstream's "cache (b) hit").
    public var reusableTrees: [FileTree]
    /// Worker threads. Defaults to the active processor count.
    public var threadCount: Int
    public var lister: ListerKind

    public init(skipPaths: Set<String> = [], reusableTrees: [FileTree] = [],
                threadCount: Int = ProcessInfo.processInfo.activeProcessorCount,
                lister: ListerKind = .automatic) {
        self.skipPaths = skipPaths
        self.reusableTrees = reusableTrees
        self.threadCount = threadCount
        self.lister = lister
    }
}

public struct ScanProgress: Sendable, Equatable {
    /// Files and folders counted so far (upstream `ScanManager::files()`).
    public var files: Int = 0
    /// Bytes counted so far (upstream `ScanManager::totalSize()`).
    public var bytes: UInt64 = 0
    public var directories: Int = 0
    /// The folder most recently listed.
    public var currentPath: String = ""

    public init() {}
}

public struct UnreadableDirectory: Sendable, Hashable {
    public let path: String
    public let errorCode: Int32

    public var isPermissionProblem: Bool { errorCode == EACCES || errorCode == EPERM }
}

public struct ScanResult: Sendable {
    public let tree: FileTree
    /// Folders that could not be listed. Upstream only logged these.
    public let unreadable: [UnreadableDirectory]
    public let duration: TimeInterval
}

public enum ScanError: Error, Sendable, Equatable {
    case cancelled
    /// The folder being scanned could not be opened.
    case rootUnreadable(path: String, errorCode: Int32)
}

public enum ScanEngine {
    /// Starts scanning `path` in the background.
    public static func start(path: String, options: ScanOptions = ScanOptions()) -> ScanOperation {
        let operation = ScanOperation(rootPath: FileTree.normalise(path), options: options)
        operation.run()
        return operation
    }

    /// Scans `path`; cancelling the calling task cancels the scan.
    public static func scan(path: String, options: ScanOptions = ScanOptions()) async throws -> ScanResult {
        let operation = start(path: path, options: options)
        return try await withTaskCancellationHandler {
            try await operation.result()
        } onCancel: {
            operation.cancel()
        }
    }
}

// MARK: - Operation

public final class ScanOperation: @unchecked Sendable {
    public let rootPath: String
    private let options: ScanOptions
    private let rootBytes: [UInt8]
    private let skipPaths: Set<[UInt8]>
    private let grafts: [[UInt8]: Int]

    private let queue = WorkQueue()
    private let hardLinks = CountedOnce()
    /// Clone groups whose data has been counted (spike (b) in docs/spikes.md). Only unmodified
    /// clones share a group; once written, a clone has its own ID and counts in full.
    private let clones = CountedOnce()
    private let cancelled = Locked(false)
    private let shared = Locked(ScanProgress())
    private let lastPath = Locked<[UInt8]>([])
    private let outcome = Locked<Outcome>(.running([]))
    private let startDate = Date()
    private var workers: [Worker] = []
    private let finishedWorkers = Locked(0)

    private enum Outcome {
        case running([CheckedContinuation<ScanResult, any Error>])
        case finished(Result<ScanResult, ScanError>)
    }

    init(rootPath: String, options: ScanOptions) {
        self.rootPath = rootPath
        self.options = options
        rootBytes = Array(rootPath.utf8)
        skipPaths = Set(options.skipPaths.map { Array(FileTree.normalise($0).utf8) })
        var grafts: [[UInt8]: Int] = [:]
        for (index, tree) in options.reusableTrees.enumerated() where tree.rootPath != rootPath {
            grafts[Array(tree.rootPath.utf8)] = index
        }
        self.grafts = grafts
    }

    public func cancel() {
        cancelled.withLock { $0 = true }
        queue.cancel()
    }

    public var isCancelled: Bool { cancelled.withLock { $0 } }

    /// A snapshot of the counters; cheap enough to poll at display rate.
    public func progress() -> ScanProgress {
        var snapshot = shared.withLock { $0 }
        snapshot.currentPath = String(decoding: lastPath.withLock { $0 }, as: UTF8.self)
        return snapshot
    }

    /// Waits for the scan to finish.
    public func result() async throws -> ScanResult {
        try await withCheckedThrowingContinuation { continuation in
            let finished: Result<ScanResult, ScanError>? = outcome.withLock { state in
                switch state {
                case var .running(waiters):
                    waiters.append(continuation)
                    state = .running(waiters)
                    return nil
                case let .finished(result):
                    return result
                }
            }
            if let finished { continuation.resume(with: finished.mapError { $0 as any Error }) }
        }
    }

    // MARK: Running

    fileprivate func run() {
        let count = max(1, min(options.threadCount, 64))
        workers = (0 ..< count).map { Worker(id: UInt16($0), lister: options.lister.make()) }
        queue.push([DirTask(path: rootBytes, parent: .none)])
        for worker in workers {
            let thread = Thread { [self] in
                #if canImport(Darwin)
                DatalessPolicy.disableMaterialisationForCurrentThread()
                #endif
                work(worker)
                let isLast = finishedWorkers.withLock { finished -> Bool in
                    finished += 1
                    return finished == workers.count
                }
                if isLast { finish() }
            }
            thread.qualityOfService = .userInitiated
            thread.name = "Filelight scan worker \(worker.id)"
            thread.start()
        }
    }

    private func work(_ worker: Worker) {
        while let task = queue.pop() {
            let newTasks = list(task, in: worker)
            queue.complete(adding: newTasks)
        }
    }

    private func isStopping() -> Bool { cancelled.withLock { $0 } }

    /// Lists one directory into the worker's store. Returns its subdirectories to scan.
    private func list(_ task: DirTask, in worker: Worker) -> [DirTask] {
        let directoryIndex = worker.directories.count
        let name = task.parent == .none ? [] : lastComponent(of: task.path)
        let nameStart = worker.intern(name)
        worker.directories.append(DirRecord(parent: task.parent, nameStart: nameStart, nameLength: UInt16(name.count),
                                            firstFile: UInt32(worker.files.count), fileCount: 0, flags: .directory, graft: -1))
        let me = DirRef(worker: worker.id, index: UInt32(directoryIndex))
        var subdirectories: [DirTask] = []
        var files = 0
        var bytes: UInt64 = 0
        var sinceCheck = 0
        var stop = isStopping()

        lastPath.withLock { $0 = task.path }

        var pathWithNUL = task.path
        pathWithNUL.append(0)
        let error = stop ? 0 : pathWithNUL.withUnsafeBufferPointer { pathBuffer in
            pathBuffer.withMemoryRebound(to: CChar.self) { cPath in
                worker.lister.list(path: cPath.baseAddress!) { nameBuffer, entry in
                    sinceCheck += 1
                    if sinceCheck >= 512 {
                        sinceCheck = 0
                        stop = isStopping()
                        if stop { return false }
                    }
                    switch entry.kind {
                    case .skip:
                        return true
                    case .file:
                        if entry.linkCount > 1, !hardLinks.insert(device: entry.device, id: entry.inode) {
                            return true // another link to this inode was already counted
                        }
                        var size = entry.isDataless ? 0 : entry.allocatedSize
                        var flags: NodeFlags = entry.isDataless ? .dataless : []
                        if entry.cloneCount > 1, !entry.isDataless,
                           !clones.insert(device: entry.device, id: entry.cloneID) {
                            size = 0 // a clone sharing this data was already counted
                            flags.insert(.sharedClone)
                        }
                        let nameStart = worker.intern(nameBuffer)
                        worker.files.append(FileRecord(size: size, nameStart: nameStart, nameLength: UInt16(nameBuffer.count),
                                                       flags: flags))
                        files += 1
                        bytes += size
                    case .directory:
                        var childPath = task.path
                        if childPath.last != UInt8(ascii: "/") { childPath.append(UInt8(ascii: "/")) }
                        childPath.append(contentsOf: nameBuffer)
                        if skipPaths.contains(childPath) {
                            let nameStart = worker.intern(nameBuffer)
                            worker.directories.append(DirRecord(parent: me, nameStart: nameStart, nameLength: UInt16(nameBuffer.count),
                                                                firstFile: 0, fileCount: 0, flags: [.directory, .excluded], graft: -1))
                        } else if let graft = grafts[childPath] {
                            let nameStart = worker.intern(nameBuffer)
                            worker.directories.append(DirRecord(parent: me, nameStart: nameStart, nameLength: UInt16(nameBuffer.count),
                                                                firstFile: 0, fileCount: 0, flags: .directory, graft: Int32(graft)))
                            files += options.reusableTrees[graft].descendantCount(FileTree.root)
                            bytes += options.reusableTrees[graft].size(FileTree.root)
                        } else {
                            subdirectories.append(DirTask(path: childPath, parent: me))
                        }
                        files += 1
                    }
                    return true
                }
            }
        }

        worker.directories[directoryIndex].fileCount = UInt32(worker.files.count) - worker.directories[directoryIndex].firstFile
        if error != 0 {
            worker.directories[directoryIndex].flags.insert(.unreadable)
            worker.unreadable.append(UnreadableDirectory(path: String(decoding: task.path, as: UTF8.self), errorCode: error))
        }
        shared.withLock {
            $0.files += files
            $0.bytes += bytes
            $0.directories += 1
        }
        return stop ? [] : subdirectories
    }

    private func lastComponent(of path: [UInt8]) -> [UInt8] {
        guard let slash = path.lastIndex(of: UInt8(ascii: "/")) else { return path }
        return Array(path[(slash + 1)...])
    }

    // MARK: Assembly

    private func finish() {
        let result: Result<ScanResult, ScanError>
        if isStopping() {
            result = .failure(.cancelled)
        } else if let rootFailure = workers.lazy.flatMap(\.unreadable).first(where: { $0.path == rootPath }) {
            result = .failure(.rootUnreadable(path: rootPath, errorCode: rootFailure.errorCode))
        } else {
            let tree = assemble()
            let unreadable = workers.flatMap(\.unreadable).sorted { $0.path < $1.path }
            result = .success(ScanResult(tree: tree, unreadable: unreadable, duration: Date().timeIntervalSince(startDate)))
        }
        let waiters: [CheckedContinuation<ScanResult, any Error>] = outcome.withLock { state in
            guard case let .running(waiters) = state else { return [] }
            state = .finished(result)
            return waiters
        }
        for waiter in waiters { waiter.resume(with: result.mapError { $0 as any Error }) }
        workers = []
    }

    /// Joins the per-worker records into one arena, children sorted largest first.
    private func assemble() -> FileTree {
        // Global numbering of directory records: worker offsets.
        var offsets: [Int] = []
        var total = 0
        for worker in workers {
            offsets.append(total)
            total += worker.directories.count
        }
        func global(_ ref: DirRef) -> Int { offsets[Int(ref.worker)] + Int(ref.index) }
        func record(_ g: Int) -> (Worker, DirRecord) {
            var w = workers.count - 1
            while offsets[w] > g { w -= 1 }
            return (workers[w], workers[w].directories[g - offsets[w]])
        }

        // Child directory lists (compressed sparse rows) and the root.
        var childCounts = [Int](repeating: 0, count: total + 1)
        var rootGlobal = -1
        for (w, worker) in workers.enumerated() {
            for (i, directory) in worker.directories.enumerated() {
                if directory.parent == .none {
                    rootGlobal = offsets[w] + i
                } else {
                    childCounts[global(directory.parent) + 1] += 1
                }
            }
        }
        precondition(rootGlobal >= 0, "scan finished without a root record")
        var childStart = childCounts
        for i in 1 ..< childStart.count { childStart[i] += childStart[i - 1] }
        var fill = childStart
        var childList = [Int](repeating: 0, count: max(0, total - 1))
        for (w, worker) in workers.enumerated() {
            for (i, directory) in worker.directories.enumerated() where directory.parent != .none {
                let p = global(directory.parent)
                childList[fill[p]] = offsets[w] + i
                fill[p] += 1
            }
        }

        // Breadth-first order, then sizes bottom-up.
        var order = [rootGlobal]
        order.reserveCapacity(total)
        var head = 0
        while head < order.count {
            let g = order[head]
            head += 1
            order.append(contentsOf: childList[childStart[g] ..< childStart[g + 1]])
        }
        var sizes = [UInt64](repeating: 0, count: total)
        var descendants = [UInt32](repeating: 0, count: total)
        for g in order.reversed() {
            let (worker, directory) = record(g)
            if directory.graft >= 0 {
                let tree = options.reusableTrees[Int(directory.graft)]
                sizes[g] = tree.size(FileTree.root)
                descendants[g] = UInt32(tree.descendantCount(FileTree.root))
                continue
            }
            var size: UInt64 = 0
            for f in Int(directory.firstFile) ..< Int(directory.firstFile + directory.fileCount) {
                size += worker.files[f].size
            }
            var count = directory.fileCount
            for child in childList[childStart[g] ..< childStart[g + 1]] {
                size += sizes[child]
                count += 1 + descendants[child]
            }
            sizes[g] = size
            descendants[g] = count
        }

        // Names: each worker's pool, plus one pool for names copied out of grafted trees.
        var pools = workers.map(\.pool)
        let graftPoolIndex = pools.count
        pools.append([])
        var graftPool: [UInt8] = []

        let (_, rootRecord) = record(rootGlobal)
        var builder = ArenaBuilder(rootSize: sizes[rootGlobal], rootDescendants: descendants[rootGlobal],
                                   rootFlags: rootRecord.flags, pools: pools, capacity: Int(descendants[rootGlobal]) + 1)

        enum Expansion {
            case scanned(Int)
            case grafted(tree: Int, node: NodeID)
        }
        var queue: [(Expansion, UInt32)] = [(.scanned(rootGlobal), 0)]
        head = 0
        while head < queue.count {
            let (expansion, arenaIndex) = queue[head]
            head += 1
            switch expansion {
            case let .scanned(g):
                let (worker, directory) = record(g)
                if directory.graft >= 0 {
                    queue.append((.grafted(tree: Int(directory.graft), node: FileTree.root), arenaIndex))
                    continue
                }
                var pending: [ArenaBuilder.Pending] = []
                let fileRange = Int(directory.firstFile) ..< Int(directory.firstFile + directory.fileCount)
                pending.reserveCapacity(fileRange.count + childStart[g + 1] - childStart[g])
                for f in fileRange {
                    let file = worker.files[f]
                    pending.append(.init(size: file.size, descendants: 0, nameStart: file.nameStart, nameLength: file.nameLength,
                                         namePool: UInt8(worker.id), flags: file.flags))
                }
                let subdirectories = Array(childList[childStart[g] ..< childStart[g + 1]])
                for child in subdirectories {
                    let (childWorker, childRecord) = record(child)
                    pending.append(.init(size: sizes[child], descendants: descendants[child], nameStart: childRecord.nameStart,
                                         nameLength: childRecord.nameLength, namePool: UInt8(childWorker.id), flags: childRecord.flags))
                }
                let placed = builder.appendChildren(of: arenaIndex, pending)
                for (i, child) in subdirectories.enumerated() {
                    let (_, childRecord) = record(child)
                    if childRecord.graft >= 0 || childList[childStart[child] ..< childStart[child + 1]].count > 0
                        || childRecord.fileCount > 0 {
                        queue.append((.scanned(child), placed[fileRange.count + i]))
                    }
                }
            case let .grafted(treeIndex, node):
                let tree = options.reusableTrees[treeIndex]
                let kids = Array(tree.children(node))
                var pending: [ArenaBuilder.Pending] = []
                pending.reserveCapacity(kids.count)
                for kid in kids {
                    let name = tree.nameBytes(kid)
                    let start = UInt32(graftPool.count)
                    graftPool.append(contentsOf: name)
                    pending.append(.init(size: tree.size(kid), descendants: UInt32(tree.descendantCount(kid)), nameStart: start,
                                         nameLength: UInt16(name.count), namePool: UInt8(graftPoolIndex),
                                         flags: tree.flags(kid)))
                }
                builder.pools[graftPoolIndex] = graftPool
                let placed = builder.appendChildren(of: arenaIndex, pending)
                for (i, kid) in kids.enumerated() where tree.childCount(kid) > 0 {
                    queue.append((.grafted(tree: treeIndex, node: kid), placed[i]))
                }
            }
        }
        builder.pools[graftPoolIndex] = graftPool
        return builder.finish(rootPath: rootPath)
    }
}

// MARK: - Worker state

struct DirRef: Hashable, Sendable {
    var worker: UInt16
    var index: UInt32
    static let none = DirRef(worker: .max, index: .max)
}

struct DirTask: Sendable {
    var path: [UInt8]
    var parent: DirRef
}

struct DirRecord {
    var parent: DirRef
    var nameStart: UInt32
    var nameLength: UInt16
    var firstFile: UInt32
    var fileCount: UInt32
    var flags: NodeFlags
    /// Index into `ScanOptions.reusableTrees`, or -1.
    var graft: Int32
}

struct FileRecord {
    var size: UInt64
    var nameStart: UInt32
    var nameLength: UInt16
    var flags: NodeFlags
}

/// Owned by exactly one thread while the scan runs; read by `assemble()` afterwards.
final class Worker: @unchecked Sendable {
    let id: UInt16
    let lister: any DirectoryLister
    var directories: [DirRecord] = []
    var files: [FileRecord] = []
    var pool: [UInt8] = []
    var unreadable: [UnreadableDirectory] = []

    init(id: UInt16, lister: any DirectoryLister) {
        self.id = id
        self.lister = lister
    }

    func intern(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        let start = UInt32(pool.count)
        pool.append(contentsOf: bytes)
        return start
    }

    func intern(_ bytes: [UInt8]) -> UInt32 {
        let start = UInt32(pool.count)
        pool.append(contentsOf: bytes)
        return start
    }
}

/// Shared stack of directories to list. `pop` blocks until there is work or the scan is over.
final class WorkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var tasks: [DirTask] = []
    /// Tasks queued or being listed.
    private var outstanding = 0
    private var isOver = false

    func push(_ newTasks: [DirTask]) {
        condition.lock()
        tasks.append(contentsOf: newTasks)
        outstanding += newTasks.count
        condition.broadcast()
        condition.unlock()
    }

    func pop() -> DirTask? {
        condition.lock()
        defer { condition.unlock() }
        while tasks.isEmpty, !isOver {
            condition.wait()
        }
        if isOver { return nil }
        return tasks.removeLast()
    }

    /// Marks one popped task done and queues what it found.
    func complete(adding newTasks: [DirTask]) {
        condition.lock()
        tasks.append(contentsOf: newTasks)
        outstanding += newTasks.count - 1
        if outstanding == 0 { isOver = true }
        condition.broadcast()
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        tasks.removeAll()
        isOver = true
        condition.broadcast()
        condition.unlock()
    }
}

/// Per-device IDs counted already, across the whole scan: inodes with more than one hard link,
/// or APFS clone groups. Subtrees reused from earlier scans (grafts) aren't in it, so a link or
/// clone with one copy inside a graft and one outside counts twice, as upstream's would.
final class CountedOnce: @unchecked Sendable {
    private struct Key: Hashable {
        let device: UInt64
        let id: UInt64
    }

    private let shards: [Locked<Set<Key>>] = (0 ..< 64).map { _ in Locked([]) }

    /// - Returns: `true` the first time an ID is seen.
    func insert(device: UInt64, id: UInt64) -> Bool {
        let shard = shards[Int(truncatingIfNeeded: (id ^ (id >> 17) ^ device) & 63)]
        return shard.withLock { $0.insert(Key(device: device, id: id)).inserted }
    }
}
