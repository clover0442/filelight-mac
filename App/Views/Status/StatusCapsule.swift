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
            HStack(spacing: 10) {
                Breadcrumb(model: model, path: path)
                    .layoutPriority(-1)
                Divider().frame(height: 14)
                Text(Format.items(tree.descendantCount(current)))
                    .monospacedDigit()
                    .fixedSize()
                if let available, available.path == path {
                    Text("\(Format.bytes(UInt64(max(available.bytes, 0)))) available")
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
                    .popover(isPresented: $showsUnreadable, arrowEdge: .top) {
                        UnreadableList(model: model)
                    }
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassSurface(in: Capsule(), fallback: .bar)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("StatusCapsule")
            .task(id: path) {
                let bytes = await Task.detached(priority: .utility) { VolumeService.availableCapacity(at: path) }.value
                if !Task.isCancelled { available = bytes.map { (path: path, bytes: $0) } }
            }
        }
    }
}

/// The current folder's path; each component goes there (scanning it if needed).
struct Breadcrumb: View {
    let model: AppModel
    let path: String

    private static let maximumShown = 4

    private var components: [(name: String, path: String)] {
        var result: [(name: String, path: String)] = []
        var partial = ""
        let volumeName = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]))?
            .volumeLocalizedName ?? "/"
        result.append((name: volumeName, path: "/"))
        for component in path.split(separator: "/") {
            partial += "/" + component
            result.append((name: String(component), path: partial))
        }
        return result
    }

    var body: some View {
        let all = components
        // As many whole folder names as fit, nearest first; the rest go in the "…" menu.
        ViewThatFits(in: .horizontal) {
            ForEach((1 ... Self.maximumShown).reversed(), id: \.self) { count in
                trail(all, showing: count)
            }
            trail(all, showing: 1).truncationMode(.middle)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Path"))
    }

    private func trail(_ all: [(name: String, path: String)], showing count: Int) -> some View {
        let shown = all.suffix(count)
        let hidden = all.dropLast(count)
        return HStack(spacing: 4) {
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
