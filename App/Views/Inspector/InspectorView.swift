// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import SwiftUI

/// Details of the selection, and the shown folder's contents by size. Replaces upstream's
/// folders sidebar; hovering a row highlights its segment and the other way round.
struct InspectorView: View {
    @Bindable var model: AppModel

    var body: some View {
        if let tree = model.tree, let current = model.current, model.phase == .ready {
            VStack(spacing: 0) {
                InspectorHeader(tree: tree, node: model.selection ?? current, shownFolder: current)
                Divider()
                ContentsList(model: model, tree: tree, folder: current)
            }
        } else {
            ContentUnavailableView("Nothing Selected", systemImage: "info.circle",
                                   description: Text("Scan a folder to see what it contains."))
        }
    }
}

struct InspectorHeader: View {
    let tree: FileTree
    let node: NodeID
    let shownFolder: NodeID

    @State private var details = ItemDetails()

    var body: some View {
        let url = tree.url(node)
        let isFolder = tree.isDirectory(node)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(nsImage: FileActions.icon(for: url))
                    .resizable()
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(FileActions.displayName(for: url))
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if let kind = details.kind {
                        Text(kind).foregroundStyle(.secondary)
                    }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                row("On disk", Format.bytes(tree.size(node)))
                if !isFolder, let logical = details.logicalSize {
                    row("Size", Format.bytes(UInt64(max(logical, 0))))
                }
                if isFolder {
                    row("Items", Format.count(tree.descendantCount(node)))
                }
                if node != shownFolder {
                    row("Share", Format.percent(tree.size(node), of: tree.size(shownFolder)))
                }
                if let modified = details.modified {
                    GridRow {
                        Text("Modified").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(modified, format: .dateTime.day().month().year().hour().minute())
                    }
                }
                row("Where", Format.abbreviatedPath(url.deletingLastPathComponent().path(percentEncoded: false)))
            }
            .font(.callout)
            if details.isUbiquitousPlaceholder || tree.flags(node).contains(.dataless) {
                Label("Not downloaded; counted as zero", systemImage: "icloud.and.arrow.down")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if tree.flags(node).contains(.excluded) {
                Label("Excluded from scans", systemImage: "eye.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .task(id: url) { details = ItemDetails.load(url) }
    }

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).monospacedDigit().lineLimit(1).truncationMode(.middle)
        }
    }
}

struct ContentsList: View {
    @Bindable var model: AppModel
    let tree: FileTree
    let folder: NodeID

    @Environment(\.undoManager) private var undoManager
    private static let limit = 1000

    var body: some View {
        let children = Array(tree.children(folder).prefix(Self.limit))
        let total = max(tree.size(folder), 1)
        List(selection: $model.selection) {
            Section {
                ForEach(children, id: \.self) { child in
                    ContentsRow(tree: tree, node: child, fraction: Double(tree.size(child)) / Double(total),
                                isHighlighted: model.hovered == .node(child))
                        .tag(child)
                        .onHover { inside in
                            if inside { model.hovered = .node(child) } else if model.hovered == .node(child) { model.hovered = nil }
                        }
                }
                if tree.childCount(folder) > children.count {
                    Text("\(tree.childCount(folder) - children.count) more items")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Contents")
            }
        }
        .contextMenu(forSelectionType: NodeID.self) { selection in
            if let node = selection.first {
                FileContextMenu(model: model, tree: tree, node: node, isShownFolder: false)
            }
        } primaryAction: { selection in
            guard let node = selection.first else { return }
            if tree.isDirectory(node) { model.zoom(into: node) } else { FileActions.open(tree.url(node)) }
        }
        .onKeyPress(.space) {
            guard let node = model.selection else { return .ignored }
            QuickLook.shared.toggle([tree.url(node)])
            return .handled
        }
        .onChange(of: model.selection) { _, node in
            if let node { QuickLook.shared.update([tree.url(node)]) }
        }
        .accessibilityIdentifier("ContentsList")
    }
}

struct ContentsRow: View {
    let tree: FileTree
    let node: NodeID
    let fraction: Double
    let isHighlighted: Bool

    var body: some View {
        let url = tree.url(node)
        HStack(spacing: 8) {
            Image(nsImage: FileActions.icon(for: url))
                .resizable()
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(tree.name(node))
                    .lineLimit(1)
                    .truncationMode(.middle)
                ProportionBar(fraction: fraction)
            }
            Spacer(minLength: 8)
            Text(Format.bytes(tree.size(node)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.12)).padding(-4)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text("\(Format.bytes(tree.size(node))), \(Format.percent(UInt64(fraction * 1000), of: 1000))"))
    }
}

/// A thin bar showing an item's share of the folder.
struct ProportionBar: View {
    let fraction: Double

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .frame(height: 3)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(.tint)
                        .frame(width: max(proxy.size.width * min(max(fraction, 0), 1), fraction > 0 ? 2 : 0))
                }
            }
            .accessibilityHidden(true)
    }
}
