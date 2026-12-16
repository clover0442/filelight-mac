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
        .defaultSize(width: 1120, height: 740)
        .commands {
            SidebarCommands()
            ToolbarCommands()
            FilelightCommands()
        }

        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServicesProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        if let path = LaunchOptions.scanPath {
            ScanCoordinator.shared.open([URL(fileURLWithPath: path, isDirectory: true)])
        }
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

/// Command-line options: `--scan <folder>` scans a folder at launch (used by the UI tests).
enum LaunchOptions {
    static var scanPath: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--scan"), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}
