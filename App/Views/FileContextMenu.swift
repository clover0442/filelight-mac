// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import SwiftUI

/// Context menu for whatever was right-clicked on the map.
struct MapItemContextMenu: View {
    let model: AppModel
    let tree: FileTree
    let item: MapItem

    var body: some View {
        switch item {
        case .centre:
            if let current = model.current {
                FileContextMenu(model: model, tree: tree, nodes: [current], isShownFolder: true)
            }
        case let .node(node):
            FileContextMenu(model: model, tree: tree, nodes: [node], isShownFolder: false)
        case let .filesGroup(parent, _, _):
            Button("Show in Finder") { FileActions.showInFinder([tree.url(parent)]) }
            Toggle("Show Small Items in Every Ring", isOn: Binding(
                get: { model.preferences.showSmallFiles },
                set: { model.preferences.showSmallFiles = $0 }
            ))
        }
    }
}

/// Upstream contextMenuContext: open, reveal, terminal, rescan, delete, plus Mac additions.
/// With several items, only the actions that make sense for all of them.
struct FileContextMenu: View {
    let model: AppModel
    let tree: FileTree
    let nodes: [NodeID]
    /// The folder at the centre of the map: no zooming, trashing or excluding it from here.
    let isShownFolder: Bool

    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let urls = nodes.map { tree.url($0) }
        if nodes.count == 1, let node = nodes.first {
            single(node)
        } else {
            Button("Open") { for url in urls { FileActions.open(url) } }
            Button("Show in Finder") { FileActions.showInFinder(urls) }
            Divider()
            Button("Quick Look") { QuickLook.shared.show(urls) }
            Button("Copy Paths") { FileActions.copyPaths(urls) }
            Divider()
            Button("Move \(nodes.count) Items to Trash") { model.moveToTrash(nodes, undoManager: undoManager) }
            Button("Delete \(nodes.count) Items Immediately…", role: .destructive) { model.requestPermanentDeletion(nodes) }
        }
    }

    @ViewBuilder
    private func single(_ node: NodeID) -> some View {
        let url = tree.url(node)
        let isFolder = tree.isDirectory(node)

        if isFolder, !isShownFolder {
            Button("Zoom In") { model.zoom(into: node) }
        }
        Button("Open") { FileActions.open(url) }
        Button("Show in Finder") { FileActions.showInFinder([url]) }
        if isFolder {
            Button("Open in Terminal") {
                FileActions.openInTerminal(url, bundleIdentifier: model.preferences.terminalApplication)
            }
        }
        Divider()
        Button("Quick Look") { QuickLook.shared.show([url]) }
        Button("Copy Path") { FileActions.copyPaths([url]) }
        if isFolder {
            Divider()
            Button("Rescan Folder") { model.rescanFolder(node) }
            if !isShownFolder {
                Button("Exclude from Scans") { model.exclude(node) }
            }
            Button("Add to Favourites") { model.preferences.addFavourite(tree.path(node)) }
        }
        if !isShownFolder {
            Divider()
            Button("Move to Trash") { model.moveToTrash([node], undoManager: undoManager) }
            Button("Delete Immediately…", role: .destructive) { model.requestPermanentDeletion([node]) }
        }
    }
}
