// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import FilelightCore
import Quartz
import SwiftUI

@main
struct FilelightApp: App {
    static let mainWindowID = "main"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup(id: Self.mainWindowID) {
            ContentView()
        }
        .defaultSize(Self.defaultWindowSize(visibleFrame: (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame))
        .commands {
            SidebarCommands()
            ToolbarCommands()
            FilelightCommands()
        }

        Settings {
            SettingsView()
        }
    }

    /// The main window's first size: 1120 by 740 points, or less so it fits the screen. macOS 26
    /// did not shrink a default size that was too big: on a 1024 by 768 display the inspector
    /// opened past the screen's right edge. Never below what the three columns need.
    static func defaultWindowSize(visibleFrame: CGRect?) -> CGSize {
        let preferred = CGSize(width: 1120, height: 740)
        guard let visible = visibleFrame else { return preferred }
        let margin: CGFloat = 40
        let columns: CGFloat = 190 + 420 + 250 // sidebar, map and inspector minimum widths
        return CGSize(width: max(min(preferred.width, visible.width - margin), columns),
                      height: max(min(preferred.height, visible.height - margin), 360))
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServicesProvider()

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let appearance = LaunchOptions.appearance { NSApp.appearance = appearance }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        registerServicesOnce()
        if let path = LaunchOptions.scanPath {
            ScanCoordinator.shared.open([URL(fileURLWithPath: path, isDirectory: true)])
        }
    }

    /// Makes "View Disk Usage Statistics" appear in the Services menu straight away after an
    /// install or update, instead of after the next login. Only once per version: it asks the
    /// pasteboard server to rescan every app's services.
    private func registerServicesOnce() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let key = "servicesRegisteredForVersion"
        guard UserDefaults.standard.string(forKey: key) != version else { return }
        UserDefaults.standard.set(version, forKey: key)
        DispatchQueue.main.async { NSUpdateDynamicServices() }
    }

    /// Folders dropped on the Dock icon, opened with "Open With", or `open -a Filelight <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        ScanCoordinator.shared.open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // The app delegate ends every window's responder chain, so it takes control of the shared
    // Quick Look panel for all of them.

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = QuickLook.shared
            panel.delegate = QuickLook.shared
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}

/// Finder's Services menu: "View Disk Usage Statistics" on a folder (upstream's service menu).
@MainActor
final class ServicesProvider: NSObject {
    @objc(viewDiskUsage:userData:error:)
    func viewDiskUsage(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else {
            error?.pointee = String(localized: "Choose a folder to view its disk usage.") as NSString
            return
        }
        NSApp.activate()
        ScanCoordinator.shared.open(urls)
    }
}

/// Command-line options, used by the UI tests: `--scan <folder>` scans a folder at launch, and
/// `--appearance light|dark` overrides the system appearance (the `-AppleInterfaceStyle`
/// argument no longer does).
enum LaunchOptions {
    static var scanPath: String? { value(after: "--scan") }

    static var appearance: NSAppearance? {
        switch value(after: "--appearance") {
        case "dark": NSAppearance(named: .darkAqua)
        case "light": NSAppearance(named: .aqua)
        default: nil
        }
    }

    private static func value(after option: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}
