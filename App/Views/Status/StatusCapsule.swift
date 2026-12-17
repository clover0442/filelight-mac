// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import SwiftUI

/// Floating status: clickable path, item count (upstream's footer) and free space.
struct StatusCapsule: View {
    let model: AppModel
    @State private var showsUnreadable = false
    @State private var available: (path: String, bytes: Int64)?

    var body: some View {
        if let tree = model.tree, let current = model.current, let path = model.currentPath {
            let items = Format.items(tree.descendantCount(current))
            let free = available.flatMap { $0.path == path ? Format.bytes(UInt64(max($0.bytes, 0))) : nil }
            // As many whole folder names as fit, then the free space goes (the sidebar shows it for
            // each volume), and only then does the current folder's name get truncated.
            ViewThatFits(in: .horizontal) {
                ForEach((1 ... Breadcrumb.maximumShown).reversed(), id: \.self) { count in
                    row(path: path, items: items, free: free, showing: count)
                }
                if free != nil {
                    row(path: path, items: items, free: nil, showing: 1)
                }
                row(path: path, items: items, free: nil, showing: 1)
                    .truncationMode(.middle)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassSurface(in: Capsule(), fallback: .bar)
            .popover(isPresented: $showsUnreadable, arrowEdge: .top) {
                UnreadableList(model: model)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("StatusCapsule")
            .task(id: path) {
                let bytes = await Task.detached(priority: .utility) { VolumeService.availableCapacity(at: path) }.value
                if !Task.isCancelled { available = bytes.map { (path: path, bytes: $0) } }
            }
        }
    }

    private func row(path: String, items: String, free: String?, showing count: Int) -> some View {
        HStack(spacing: 10) {
            Breadcrumb(model: model, path: path, showing: count)
                .layoutPriority(-1)
            Divider().frame(height: 14)
            Text(items)
                .monospacedDigit()
                .fixedSize()
            if let free {
                Text("\(free) available")
                    .monospacedDigit()
                    .fixedSize()
            }
            if !model.unreadable.isEmpty {
                Button {
                    showsUnreadable = true
                } label: {
                    Label("\(model.unreadable.count) unreadable", systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(Text("Some folders couldn't be read"))
            }
        }
    }
}

/// The current folder's path, nearest folders last; each one goes there (scanning it if needed),
/// and the folders that aren't shown are in the "…" menu.
struct Breadcrumb: View {
    let model: AppModel
    let path: String
    /// How many folder names to show, the current folder included.
    let showing: Int

    static let maximumShown = 4

    private static let volumeName = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]))?
        .volumeLocalizedName ?? "/"

    private var components: [(name: String, path: String)] {
        var result: [(name: String, path: String)] = [(name: Self.volumeName, path: "/")]
        var partial = ""
        for component in path.split(separator: "/") {
            partial += "/" + component
            result.append((name: String(component), path: partial))
        }
        return result
    }

    var body: some View {
        let all = components
        let shown = all.suffix(showing)
        let hidden = all.dropLast(showing)
        HStack(spacing: 4) {
            if !hidden.isEmpty {
                Menu {
                    ForEach(Array(hidden.enumerated()), id: \.offset) { _, item in
                        Button(item.name) { model.open(path: item.path) }
                    }
                } label: {
                    Text("…")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                chevron
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { index, item in
                if index > 0 { chevron }
                if index == shown.count - 1 {
                    Text(item.name)
                        .foregroundStyle(.primary)
                } else {
                    Button(item.name) { model.open(path: item.path) }
                        .buttonStyle(.plain)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Path"))
    }

    private var chevron: some View {
        Image(systemName: "chevron.compact.right")
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// Folders the last scan couldn't read, with the Full Disk Access shortcut.
struct UnreadableList: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(model.unreadable.count) folders couldn't be read")
                .font(.headline)
            Text("Their contents aren't included in the sizes shown.")
                .foregroundStyle(.secondary)
            List(model.unreadable.prefix(200), id: \.path) { item in
                VStack(alignment: .leading) {
                    Text(Format.abbreviatedPath(item.path))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(String(cString: strerror(item.errorCode)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 380, height: 180)
            if !model.permissionProblems.isEmpty, Permissions.fullDiskAccessStatus() != .granted {
                Button("Allow Full Disk Access…") {
                    model.isFullDiskAccessSheetPresented = true
                }
            }
        }
        .padding()
    }
}
