// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import SwiftUI

enum SidebarItem: Hashable {
    case home
    case volume(URL)
    case favourite(String)
    case recent(String)

    var path: String {
        switch self {
        case .home: NSHomeDirectory()
        case let .volume(url): url.path(percentEncoded: false)
        case let .favourite(path), let .recent(path): path
        }
    }
}

/// Places to scan (replaces upstream's overview page): home, volumes with capacity, favourites
/// and recent scans.
struct SidebarView: View {
    let model: AppModel
    @Binding var isChoosingFolder: Bool

    @State private var volumes = VolumeService.shared
    private var preferences: Preferences { model.preferences }

    var body: some View {
        List(selection: selection) {
            Section("Locations") {
                Label("Home", systemImage: "house")
                    .tag(SidebarItem.home)
                ForEach(volumes.volumes) { volume in
                    VolumeRow(volume: volume)
                        .tag(SidebarItem.volume(volume.url))
                }
                Button {
                    isChoosingFolder = true
                } label: {
                    Label("Other Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.plain)
            }
            Section("Favourites") {
                if preferences.favourites.isEmpty {
                    Text("Drag folders here")
                        .foregroundStyle(.tertiary)
                        .selectionDisabled()
                }
                ForEach(preferences.favourites, id: \.self) { path in
                    Label(Self.name(of: path), systemImage: "folder")
                        .help(Format.abbreviatedPath(path))
                        .tag(SidebarItem.favourite(path))
                        .contextMenu {
                            Button("Show in Finder") { FileActions.showInFinder([URL(fileURLWithPath: path)]) }
                            Button("Remove from Favourites") { preferences.favourites.removeAll { $0 == path } }
                        }
                }
                .onMove { from, to in preferences.favourites.move(fromOffsets: from, toOffset: to) }
            }
            if !preferences.recents.isEmpty {
                Section("Recent") {
                    ForEach(preferences.recents, id: \.self) { path in
                        Label(Self.name(of: path), systemImage: "clock")
                            .help(Format.abbreviatedPath(path))
                            .tag(SidebarItem.recent(path))
                            .contextMenu {
                                Button("Remove from Recent") { preferences.recents.removeAll { $0 == path } }
                                Button("Clear Recent") { preferences.recents.removeAll() }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        // Folders dropped on the sidebar become favourites.
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { $0.isFileURL && Self.isFolder($0) }
            for url in folders { preferences.addFavourite(FileTree.normalise(url.path(percentEncoded: false))) }
            return !folders.isEmpty
        }
        .accessibilityIdentifier("Sidebar")
    }

    /// Highlights the location being shown; choosing one scans it.
    private var selection: Binding<SidebarItem?> {
        Binding {
            guard let path = model.currentPath else { return nil }
            if path == NSHomeDirectory() { return .home }
            if let volume = volumes.volumes.first(where: { $0.url.path(percentEncoded: false) == path
                || FileTree.normalise($0.url.path(percentEncoded: false)) == path }) {
                return .volume(volume.url)
            }
            if preferences.favourites.contains(path) { return .favourite(path) }
            if preferences.recents.contains(path) { return .recent(path) }
            return nil
        } set: { item in
            guard let item else { return }
            model.open(path: item.path)
        }
    }

    static func name(of path: String) -> String {
        FileManager.default.displayName(atPath: path)
    }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }
}

struct VolumeRow: View {
    let volume: Volume

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(volume.name, systemImage: volume.symbolName)
            if volume.totalCapacity > 0 {
                ProgressView(value: volume.usedFraction)
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
                    .tint(volume.usedFraction > 0.9 ? .orange : .accentColor)
                    .padding(.leading, 26)
                Text("\(Format.bytes(UInt64(max(volume.availableCapacity, 0)))) available of \(Format.bytes(UInt64(max(volume.totalCapacity, 0))))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 26)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
