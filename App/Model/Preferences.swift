// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import Foundation
import Observation

/// User settings, stored in UserDefaults under upstream's kcfg key names where one exists
/// (filelightsettings.kcfg: scanAcrossMounts, scanRemoteMounts, showSmallFiles, contrast,
/// scheme, skipList). Upstream did not persist the ring depth; this port does.
@MainActor
@Observable
final class Preferences {
    static let shared = Preferences(defaults: .standard)

    enum Key {
        static let scanAcrossMounts = "scanAcrossMounts"
        static let scanRemoteMounts = "scanRemoteMounts"
        static let showSmallFiles = "showSmallFiles"
        static let contrast = "contrast"
        static let scheme = "scheme"
        static let skipList = "skipList"
        static let defaultRingDepth = "defaultRingDepth"
        static let terminalApplication = "terminalApplication"
        static let favourites = "favourites"
        static let recents = "recents"
        static let didShowFullDiskAccessIntro = "didShowFullDiskAccessIntro"
    }

    static let maximumRecents = 10
    static let ringDepthRange = 1 ... 10

    @ObservationIgnored private let defaults: UserDefaults

    var scanAcrossMounts: Bool { didSet { defaults.set(scanAcrossMounts, forKey: Key.scanAcrossMounts) } }
    var scanRemoteMounts: Bool { didSet { defaults.set(scanRemoteMounts, forKey: Key.scanRemoteMounts) } }
    var showSmallFiles: Bool { didSet { defaults.set(showSmallFiles, forKey: Key.showSmallFiles) } }
    /// 0 to 100, as upstream.
    var contrast: Int { didSet { defaults.set(contrast, forKey: Key.contrast) } }
    var scheme: FilelightCore.ColorScheme { didSet { defaults.set(scheme.rawValue, forKey: Key.scheme) } }
    /// Folders never descended into (upstream skipList).
    var skipList: [String] { didSet { defaults.set(skipList, forKey: Key.skipList) } }
    var defaultRingDepth: Int { didSet { defaults.set(defaultRingDepth, forKey: Key.defaultRingDepth) } }
    /// Bundle identifier of the app used by Open in Terminal.
    var terminalApplication: String { didSet { defaults.set(terminalApplication, forKey: Key.terminalApplication) } }
    var favourites: [String] { didSet { defaults.set(favourites, forKey: Key.favourites) } }
    var recents: [String] { didSet { defaults.set(recents, forKey: Key.recents) } }
    var didShowFullDiskAccessIntro: Bool {
        didSet { defaults.set(didShowFullDiskAccessIntro, forKey: Key.didShowFullDiskAccessIntro) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        scanAcrossMounts = defaults.bool(forKey: Key.scanAcrossMounts)
        scanRemoteMounts = defaults.bool(forKey: Key.scanRemoteMounts)
        showSmallFiles = defaults.bool(forKey: Key.showSmallFiles)
        contrast = (defaults.object(forKey: Key.contrast) as? Int).map { min(max($0, 0), 100) } ?? 75
        // Upstream stored the scheme as an int (0 rainbow, 1 KDE, 2 high contrast).
        if let name = defaults.string(forKey: Key.scheme), let value = FilelightCore.ColorScheme(rawValue: name) {
            scheme = value
        } else {
            scheme = .rainbow
        }
        skipList = defaults.stringArray(forKey: Key.skipList) ?? ScanPlanner.defaultSkipList
        let depth = defaults.object(forKey: Key.defaultRingDepth) as? Int ?? RadialLayout.defaultRingDepth
        defaultRingDepth = min(max(depth, Self.ringDepthRange.lowerBound), Self.ringDepthRange.upperBound)
        terminalApplication = defaults.string(forKey: Key.terminalApplication) ?? "com.apple.Terminal"
        favourites = defaults.stringArray(forKey: Key.favourites) ?? []
        recents = defaults.stringArray(forKey: Key.recents) ?? []
        didShowFullDiskAccessIntro = defaults.bool(forKey: Key.didShowFullDiskAccessIntro)
    }

    var scanSettings: ScanSettings {
        ScanSettings(scanAcrossMounts: scanAcrossMounts, scanRemoteMounts: scanRemoteMounts, skipList: skipList)
    }

    func noteRecent(_ path: String) {
        var list = recents.filter { $0 != path }
        list.insert(path, at: 0)
        recents = Array(list.prefix(Self.maximumRecents))
    }

    func addFavourite(_ path: String) {
        guard !favourites.contains(path) else { return }
        favourites.append(path)
    }

    func exclude(_ path: String) {
        let path = FileTree.normalise(path)
        guard !skipList.contains(path) else { return }
        skipList.append(path)
    }
}
