// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import FilelightCore
import Foundation
import Observation

/// Something under the pointer or selected on the map.
enum MapItem: Hashable, Sendable {
    /// The centre disc: the folder being shown.
    case centre
    case node(NodeID)
    /// The "N files" segment of small items in `parent`.
    case filesGroup(parent: NodeID, count: Int, size: UInt64)

    var node: NodeID? {
        if case let .node(id) = self { return id }
        return nil
    }
}

/// The state of one window: the scan it shows, which folder, navigation history, selection.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable, Sendable {
        case empty
        case scanning
        case ready
        case failed(LoadFailure)
    }

    struct LoadFailure: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case notFound
            case notAFolder
            case permissionDenied
            case other(Int32)
        }

        let path: String
        let reason: Reason
    }

    struct AlertItem: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let message: String
    }

    struct LayoutResult {
        let map: RadialMap
        let colors: [[SegmentColor]]
    }

    private enum Intent {
        case visit, back, forward, replace
    }

    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored let coordinator: ScanCoordinator

    private(set) var phase: Phase = .empty
    private(set) var tree: FileTree?
    /// Bumped whenever `tree` changes, so views and caches can compare cheaply.
    private(set) var treeVersion = 0
    /// The folder at the centre of the map.
    private(set) var current: NodeID?
    /// The focused item: the one the map highlights and the arrow keys move from. Setting it
    /// selects only that item.
    var selection: NodeID? {
        didSet {
            if !isSelectingSeveral { selectedNodes = selection.map { [$0] } ?? [] }
        }
    }
    /// Everything selected; more than `selection` after a multiple selection in the inspector.
    private(set) var selectedNodes: Set<NodeID> = []
    @ObservationIgnored private var isSelectingSeveral = false
    /// What the pointer is over, on the map or in the inspector list.
    var hovered: MapItem?
    var ringDepth: Int
    private(set) var progress = ScanProgress()
    /// The folder being scanned, while `phase == .scanning`.
    private(set) var scanningPath: String?
    private(set) var unreadable: [UnreadableDirectory] = []
    private(set) var history = NavigationHistory()
    var isInspectorPresented = true
    var isFullDiskAccessSheetPresented = false
    var isChoosingFolder = false
    var alert: AlertItem?
    /// Paths waiting for confirmation of Delete Immediately.
    var pendingPermanentDeletion: [String]?

    @ObservationIgnored private var operation: ScanOperation?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var layoutMemo: (key: LayoutKey, result: LayoutResult)?

    init(preferences: Preferences = .shared, coordinator: ScanCoordinator = .shared) {
        self.preferences = preferences
        self.coordinator = coordinator
        ringDepth = preferences.defaultRingDepth
        coordinator.register(self)
    }

    deinit {
        // Both are Sendable; the coordinator holds windows weakly, so no unregistering is needed.
        operation?.cancel()
        loadTask?.cancel()
    }

    // MARK: Selection

    /// Selects several items (the inspector list); the focus stays put if it is one of them.
    func select(_ nodes: Set<NodeID>) {
        isSelectingSeveral = true
        defer { isSelectingSeveral = false }
        selectedNodes = nodes
        if let selection, nodes.contains(selection) { return }
        selection = nodes.min()
    }

    /// The selected items in tree order (largest first among siblings), for file actions.
    var orderedSelection: [NodeID] { selectedNodes.sorted() }

    // MARK: Derived state

    var currentPath: String? {
        guard let tree, let current else { return nil }
        return tree.path(current)
    }

    var currentURL: URL? {
        guard let tree, let current else { return nil }
        return tree.url(current)
    }

    var windowTitle: String {
        if let tree, let current {
            return current == tree.root && tree.rootPath == "/" ? volumeName(for: "/") : tree.name(current)
        }
        if phase == .scanning, let scanningPath { return (scanningPath as NSString).lastPathComponent }
        return "Filelight"
    }

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }
    var canGoUp: Bool { currentPath.map { $0 != "/" } ?? false }
    var isScanning: Bool { phase == .scanning }
    var permissionProblems: [UnreadableDirectory] { unreadable.filter(\.isPermissionProblem) }

    private func volumeName(for path: String) -> String {
        let url = URL(fileURLWithPath: path)
        return (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? path
    }

    // MARK: Navigation

    /// Shows the folder at `path`, scanning it if no cached scan covers it.
    func open(path: String) {
        navigate(to: FileTree.normalise(path), intent: .visit)
    }

    func open(_ url: URL) {
        open(path: url.path(percentEncoded: false))
    }

    /// Zooms into a folder on the map.
    func zoom(into node: NodeID) {
        guard let tree, tree.isDirectory(node) else { return }
        open(path: tree.path(node))
    }

    func goBack() {
        guard let path = history.back.last else { return }
        navigate(to: path, intent: .back)
    }

    func goForward() {
        guard let path = history.forward.last else { return }
        navigate(to: path, intent: .forward)
    }

    /// Enclosing folder. Above the scanned folder this scans the parent and reuses the current
    /// scan for the part already known (upstream `slotUp`).
    func goUp() {
        guard let path = currentPath, path != "/" else { return }
        open(path: (path as NSString).deletingLastPathComponent)
    }

    private func navigate(to path: String, intent: Intent) {
        if let tree, let node = tree.node(atPath: path), tree.isDirectory(node) {
            cancelLoading()
            show(node, in: tree, intent: intent)
            return
        }
        load(path: path, intent: intent)
    }

    private func show(_ node: NodeID, in tree: FileTree, intent: Intent) {
        current = node
        selection = nil
        hovered = nil
        phase = .ready
        let path = tree.path(node)
        switch intent {
        case .visit: history.visit(path)
        case .back: _ = history.goBack()
        case .forward: _ = history.goForward()
        case .replace: history.replaceCurrent(with: path)
        }
    }

    // MARK: Scanning

    /// Rescans everything this window's scan covers, staying on the current folder (⌘R).
    func rescan() {
        guard let tree, let path = currentPath else { return }
        load(path: path, intent: .replace, scanRoot: tree.rootPath, invalidating: [tree.rootPath])
    }

    /// Rescans one folder; the rest of the scan is reused (upstream `invalidateCacheFor`).
    func rescanFolder(_ node: NodeID) {
        guard let tree, let path = currentPath else { return }
        load(path: path, intent: .replace, scanRoot: tree.rootPath, invalidating: [tree.path(node)])
    }

    /// Stops the running scan and returns to what was shown before.
    func stopScan() {
        operation?.cancel()
        if operation == nil, loadTask != nil {
            cancelLoading()
            phase = tree == nil ? .empty : .ready
        }
    }

    private func cancelLoading() {
        operation?.cancel()
        operation = nil
        loadTask?.cancel()
        loadTask = nil
        scanningPath = nil
    }

    static func validate(_ path: String) -> LoadFailure? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return LoadFailure(path: path, reason: .notFound)
        }
        guard isDirectory.boolValue else { return LoadFailure(path: path, reason: .notAFolder) }
        // Qualified: @Observable gives this class an access(keyPath:) method.
        if Darwin.access(path, R_OK | X_OK) != 0 {
            return LoadFailure(path: path, reason: errno == EACCES || errno == EPERM ? .permissionDenied : .other(errno))
        }
        return nil
    }

    /// Shows `path`, from the cache if possible, otherwise by scanning `scanRoot` (default:
    /// `path` itself) after dropping `invalidating` from the cache.
    private func load(path: String, intent: Intent, scanRoot: String? = nil, invalidating: [String] = []) {
        cancelLoading()
        let root = scanRoot ?? path
        if let failure = Self.validate(root) {
            phase = .failed(failure)
            return
        }
        scanningPath = root
        progress = ScanProgress()
        phase = .scanning
        let cache = coordinator.cache
        loadTask = Task { [weak self] in
            for path in invalidating { await cache.invalidate(path: path) }
            let lookup = await cache.lookup(path: root)
            guard let self, !Task.isCancelled else {
                if case let .miss(reusable) = lookup { for tree in reusable { await cache.store(tree) } }
                return
            }
            switch lookup {
            case let .hit(tree, _):
                self.loadTask = nil
                self.finishLoading(tree: tree, unreadable: nil, target: path, intent: intent)
            case let .miss(reusable):
                await self.scan(root: root, reusable: reusable, target: path, intent: intent)
            }
        }
    }

    private func scan(root: String, reusable: [FileTree], target: String, intent: Intent) async {
        let skip = ScanPlanner.skipPaths(forScanning: root, settings: preferences.scanSettings, mounts: MountTable.current())
        let operation = ScanEngine.start(path: root, options: ScanOptions(skipPaths: skip, reusableTrees: reusable))
        self.operation = operation
        let poll = Task { [weak self] in
            while !Task.isCancelled {
                self?.progress = operation.progress()
                try? await Task.sleep(for: .milliseconds(66))
            }
        }
        defer { poll.cancel() }

        do {
            let result = try await operation.result()
            await coordinator.cache.store(result.tree)
            guard self.operation === operation else { return }
            self.operation = nil
            loadTask = nil
            preferences.noteRecent(root)
            finishLoading(tree: result.tree, unreadable: result.unreadable, target: target, intent: intent)
        } catch {
            for tree in reusable { await coordinator.cache.store(tree) }
            guard self.operation === operation else { return }
            self.operation = nil
            loadTask = nil
            scanningPath = nil
            if case let ScanError.rootUnreadable(path, code) = error {
                let reason: LoadFailure.Reason = code == EACCES || code == EPERM ? .permissionDenied : .other(code)
                phase = .failed(LoadFailure(path: path, reason: reason))
            } else {
                phase = tree == nil ? .empty : .ready
            }
        }
    }

    private func finishLoading(tree: FileTree, unreadable: [UnreadableDirectory]?, target: String, intent: Intent) {
        // A cached scan has no list of its own; keep ours only if it is about the same scan.
        if unreadable == nil, self.tree?.rootPath != tree.rootPath {
            self.unreadable = []
        }
        self.tree = tree
        treeVersion += 1
        scanningPath = nil
        if let unreadable {
            self.unreadable = unreadable
            if !unreadable.isEmpty, unreadable.contains(where: \.isPermissionProblem),
               Permissions.fullDiskAccessStatus() == .denied, !preferences.didShowFullDiskAccessIntro {
                isFullDiskAccessSheetPresented = true
            }
        }
        var node = tree.root
        if let found = tree.node(atPath: target), tree.isDirectory(found) { node = found }
        show(node, in: tree, intent: intent)
    }

    // MARK: Layout

    private struct LayoutKey: Equatable {
        let treeVersion: Int
        let current: NodeID
        let depth: Int
        let side: Int
        let showSmallFiles: Bool
        let colors: ColorSettings
    }

    /// The rings for the current folder in a view whose shorter side is `side` points.
    /// Bigger views show more detail, as upstream did when the window was resized.
    func layout(side: Double, colors: ColorSettings) -> LayoutResult? {
        guard let tree, let current, phase == .ready else { return nil }
        let key = LayoutKey(treeVersion: treeVersion, current: current, depth: ringDepth, side: Int(side),
                            showSmallFiles: preferences.showSmallFiles, colors: colors)
        if let memo = layoutMemo, memo.key == key { return memo.result }
        let parameters = RadialLayout.Parameters(
            requestedDepth: ringDepth,
            mapHeight: RadialLayout.mapHeight(forViewSide: Double(key.side), visibleDepth: ringDepth),
            margin: RadialLayout.upstreamMargin,
            showSmallFiles: preferences.showSmallFiles,
            angles: .precise
        )
        let map = RadialLayout.make(tree: tree, root: current, parameters: parameters)
        let result = LayoutResult(map: map, colors: SegmentColors.colors(for: map, tree: tree, settings: colors))
        layoutMemo = (key, result)
        return result
    }

    func moreRings() {
        ringDepth = min(ringDepth + 1, Preferences.ringDepthRange.upperBound)
    }

    func fewerRings() {
        ringDepth = max(ringDepth - 1, Preferences.ringDepthRange.lowerBound)
    }

    var canShowMoreRings: Bool { ringDepth < Preferences.ringDepthRange.upperBound }
    var canShowFewerRings: Bool { ringDepth > Preferences.ringDepthRange.lowerBound }

    // MARK: Changing files

    /// Moves items to the Trash, updates the map, and registers Undo (which puts them back).
    func moveToTrash(_ nodes: [NodeID], undoManager: UndoManager?) {
        guard let tree else { return }
        var moved: [(original: URL, trashed: URL)] = []
        var failures: [String] = []
        for node in nodes where node != tree.root && !tree.isRemoved(node) {
            let url = tree.url(node)
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                if let resulting { moved.append((url, resulting as URL)) }
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        itemsRemoved(moved.map { $0.original.path(percentEncoded: false) })
        if !moved.isEmpty, let undoManager {
            let pairs = moved
            undoManager.registerUndo(withTarget: self) { model in
                MainActor.assumeIsolated { model.putBack(pairs) }
            }
            undoManager.setActionName(String(localized: "Move to Trash"))
        }
        if !failures.isEmpty {
            alert = AlertItem(title: String(localized: "Some items couldn't be moved to the Trash"),
                              message: failures.joined(separator: "\n"))
        }
    }

    private func putBack(_ pairs: [(original: URL, trashed: URL)]) {
        var failures: [String] = []
        for pair in pairs {
            do {
                try FileManager.default.moveItem(at: pair.trashed, to: pair.original)
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        if !failures.isEmpty {
            alert = AlertItem(title: String(localized: "Some items couldn't be put back"),
                              message: failures.joined(separator: "\n"))
        }
        guard let tree, let path = currentPath else { return }
        let parents = Set(pairs.map { $0.original.deletingLastPathComponent().path(percentEncoded: false) })
        load(path: path, intent: .replace, scanRoot: tree.rootPath, invalidating: Array(parents))
    }

    /// Asks for confirmation, then deletes without the Trash (see `confirmPermanentDeletion`).
    func requestPermanentDeletion(_ nodes: [NodeID]) {
        guard let tree else { return }
        let paths = nodes.filter { $0 != tree.root }.map { tree.path($0) }
        if !paths.isEmpty { pendingPermanentDeletion = paths }
    }

    func confirmPermanentDeletion() {
        guard let paths = pendingPermanentDeletion else { return }
        pendingPermanentDeletion = nil
        var deleted: [String] = []
        var failures: [String] = []
        for path in paths {
            do {
                try FileManager.default.removeItem(atPath: path)
                deleted.append(path)
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        itemsRemoved(deleted)
        if !failures.isEmpty {
            alert = AlertItem(title: String(localized: "Some items couldn't be deleted"),
                              message: failures.joined(separator: "\n"))
        }
    }

    private func itemsRemoved(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        removeEntries(atPaths: paths)
        coordinator.itemsRemoved(paths, by: self)
    }

    /// Drops deleted items from this window's scan (also called when another window deleted them).
    func removeEntries(atPaths paths: [String]) {
        guard var tree, let shownPath = currentPath else { return }
        var changed = false
        for path in paths {
            if let node = tree.node(atPath: path), tree.remove(node) { changed = true }
        }
        guard changed else { return }
        self.tree = tree
        treeVersion += 1
        let remaining = selectedNodes.filter { !tree.isRemoved($0) && tree.node(atPath: tree.path($0)) != nil }
        if remaining != selectedNodes { select(remaining) }
        hovered = nil
        // If the folder shown went away, fall back to the nearest folder that still exists.
        var path = shownPath
        while tree.node(atPath: path) == nil, path != tree.rootPath, path != "/" {
            path = (path as NSString).deletingLastPathComponent
        }
        if let node = tree.node(atPath: path), node != current {
            current = node
            history.replaceCurrent(with: path)
        }
    }

    /// Adds a folder to the exclusion list and rescans without it.
    func exclude(_ node: NodeID) {
        guard let tree else { return }
        preferences.exclude(tree.path(node))
        rescanFolder(tree.parent(node) ?? tree.root)
    }
}
