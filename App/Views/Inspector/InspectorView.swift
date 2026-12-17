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
            let several = model.selectedNodes.count > 1
            VStack(spacing: 0) {
                // One header height whatever is selected, so the list below never moves under the
                // pointer: a shift-click that grew the selection used to pull the next row up under
                // it. The item header stays in the layout, hidden, beneath the summary of several.
                ZStack(alignment: .topLeading) {
                    InspectorHeader(tree: tree, node: model.selection ?? current, shownFolder: current)
                        .opacity(several ? 0 : 1)
                        .allowsHitTesting(!several)
                        .accessibilityHidden(several)
                    if several {
                        MultipleSelectionHeader(tree: tree, nodes: model.orderedSelection)
                    }
                }
                Divider()
                ContentsList(model: model, tree: tree, folder: current)
            }
        } else {
            ContentUnavailableView("Nothing Selected", systemImage: "info.circle",
                                   description: Text("Scan a folder to see what it contains."))
        }
    }
}

/// Several items selected in the list: how many, and how much space they take together.
struct MultipleSelectionHeader: View {
    let tree: FileTree
    let nodes: [NodeID]

    var body: some View {
        let total = nodes.reduce(UInt64(0)) { $0 + tree.size($1) }
        HStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(nodes.count) items selected")
                    .font(.title3.weight(.semibold))
                Text("\(Format.bytes(total)) on disk")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding()
        .accessibilityElement(children: .combine)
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
                // The same lines for every item, present before the details load, so the header
                // keeps one height (see InspectorView).
                let name = FileActions.displayName(for: url)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(name)
                    Text(verbatim: details.kind ?? " ").foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                row("On disk", node == shownFolder
                    ? Format.bytes(tree.size(node))
                    : "\(Format.bytes(tree.size(node))) (\(Format.percent(tree.size(node), of: tree.size(shownFolder))))")
                if isFolder {
                    row("Items", Format.count(tree.descendantCount(node)))
                } else {
                    row("Size", details.logicalSize.map { Format.bytes(UInt64(max($0, 0))) } ?? "")
                }
                GridRow {
                    Text("Modified").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    if let modified = details.modified {
                        Text(modified, format: .dateTime.day().month().year().hour().minute())
                    } else {
                        Text(verbatim: "")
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
            if tree.flags(node).contains(.sharedClone) {
                // An APFS clone: its data is shared with a copy whose size already includes it.
                Label("Shares its storage with a copy counted elsewhere", systemImage: "square.on.square")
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
        List(selection: Binding(get: { model.selectedNodes }, set: { model.select($0) })) {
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
            if !selection.isEmpty {
                FileContextMenu(model: model, tree: tree, nodes: selection.sorted(), isShownFolder: false)
            }
        } primaryAction: { selection in
            // Double-click or Return: zoom into a lone folder, otherwise open the items.
            if selection.count == 1, let node = selection.first, tree.isDirectory(node) {
                model.zoom(into: node)
            } else {
                for node in selection.sorted() { FileActions.open(tree.url(node)) }
            }
        }
        .onKeyPress(.space) {
            guard !model.selectedNodes.isEmpty else { return .ignored }
            QuickLook.shared.toggle(model.orderedSelection.map { tree.url($0) })
            return .handled
        }
        .onChange(of: model.selectedNodes) { _, nodes in
            if !nodes.isEmpty { QuickLook.shared.update(nodes.sorted().map { tree.url($0) }) }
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
