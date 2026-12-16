// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import Foundation
import Observation

/// A mounted volume for the sidebar (replaces upstream's `readMounts()` overview page).
struct Volume: Identifiable, Hashable, Sendable {
    var id: URL { url }
    let url: URL
    let name: String
    let totalCapacity: Int64
    /// Free space including purgeable space, as Finder reports it.
    let availableCapacity: Int64
    let isInternal: Bool
    let isRemovable: Bool
    let isLocal: Bool
    let isRoot: Bool

    var usedCapacity: Int64 { max(totalCapacity - availableCapacity, 0) }
    var usedFraction: Double { totalCapacity > 0 ? Double(usedCapacity) / Double(totalCapacity) : 0 }

    var symbolName: String {
        if isRoot || isInternal { return "internaldrive" }
        if !isLocal { return "server.rack" }
        return isRemovable ? "externaldrive.fill" : "externaldrive"
    }
}

@MainActor
@Observable
final class VolumeService {
    static let shared = VolumeService()

    private(set) var volumes: [Volume] = []
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    nonisolated private static let keys: [URLResourceKey] = [
        .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey, .volumeIsRemovableKey,
        .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey,
    ]

    init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    /// Reads the mounted volumes off the main thread: capacity "for important usage" asks the
    /// system to total purgeable space, which can take seconds, and a slow network volume longer.
    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let volumes = await Task.detached(priority: .utility) { Self.mountedVolumes() }.value
            guard !Task.isCancelled, let self else { return }
            self.volumes = volumes
        }
    }

    nonisolated private static func mountedVolumes() -> [Volume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap(volume(at:)).sorted { lhs, rhs in
            if lhs.isRoot != rhs.isRoot { return lhs.isRoot }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Free space for the volume holding `path`. Can block for a while; call it off the main thread.
    nonisolated static func availableCapacity(at path: String) -> Int64? {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        return values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map { Int64($0) }
    }

    nonisolated private static func volume(at url: URL) -> Volume? {
        guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsBrowsable ?? true else {
            return nil
        }
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let available = values.volumeAvailableCapacityForImportantUsage
            ?? Int64(values.volumeAvailableCapacity ?? 0)
        return Volume(
            url: url,
            name: values.volumeLocalizedName ?? url.lastPathComponent,
            totalCapacity: total,
            availableCapacity: available,
            isInternal: values.volumeIsInternal ?? false,
            isRemovable: values.volumeIsRemovable ?? false,
            isLocal: values.volumeIsLocal ?? true,
            isRoot: values.volumeIsRootFileSystem ?? false
        )
    }
}
