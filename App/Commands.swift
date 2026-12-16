// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import FilelightCore
import SwiftUI

extension FocusedValues {
    /// The model of the window the menu commands act on.
    @Entry var appModel: AppModel?
}

/// Menu bar commands (upstream GlobalMenu.qml and its actions).
struct FilelightCommands: Commands {
    @FocusedValue(\.appModel) private var model
    private let preferences = Preferences.shared

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Scan Folder…") { model?.isChoosingFolder = true }
                .keyboardShortcut("o")
                .disabled(model == nil)
            Button("Scan Home Folder") { model?.open(path: NSHomeDirectory()) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(model == nil)
            Button("Scan Startup Disk") { model?.open(path: "/") }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model == nil)
            Menu("Scan Recent") {
                ForEach(preferences.recents, id: \.self) { path in
                    Button(Format.abbreviatedPath(path)) { model?.open(path: path) }
                }
                if !preferences.recents.isEmpty {
                    Divider()
                    Button("Clear Menu") { preferences.recents.removeAll() }
                }
            }
            .disabled(model == nil || preferences.recents.isEmpty)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Path") {
                if let urls = targetURLs(includingShownFolder: true) { FileActions.copyPaths(urls) }
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(targetURLs(includingShownFolder: true) == nil)
            Button("Quick Look") {
                if let urls = targetURLs(includingShownFolder: false) { QuickLook.shared.toggle(urls) }
            }
            .keyboardShortcut("y")
            .disabled(targetURLs(includingShownFolder: false) == nil)
            Divider()
            Button("Move to Trash") {
                if let model, let node = model.selection {
                    model.moveToTrash([node], undoManager: NSApp.keyWindow?.undoManager)
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model?.selection == nil)
            Button("Delete Immediately…") {
                if let model, let node = model.selection { model.requestPermanentDeletion([node]) }
            }
            .keyboardShortcut(.delete, modifiers: [.command, .option])
            .disabled(model?.selection == nil)
        }

        CommandGroup(before: .toolbar) {
            Button("More Rings") { model?.moreRings() }
                .keyboardShortcut("+")
                .disabled(!(model?.canShowMoreRings ?? false))
            Button("Fewer Rings") { model?.fewerRings() }
                .keyboardShortcut("-")
                .disabled(!(model?.canShowFewerRings ?? false))
            Divider()
            Button {
                model?.isInspectorPresented.toggle()
            } label: {
                if model?.isInspectorPresented ?? true { Text("Hide Inspector") } else { Text("Show Inspector") }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(model == nil)
            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { model?.goBack() }
                .keyboardShortcut("[")
                .disabled(!(model?.canGoBack ?? false))
            Button("Forward") { model?.goForward() }
                .keyboardShortcut("]")
                .disabled(!(model?.canGoForward ?? false))
            Button("Enclosing Folder") { model?.goUp() }
                .keyboardShortcut(.upArrow)
                .disabled(!(model?.canGoUp ?? false) || model?.phase != .ready)
            Divider()
            Button("Home") { model?.open(path: NSHomeDirectory()) }
                .keyboardShortcut("h", modifiers: [.command, .option])
                .disabled(model == nil)
            Divider()
            Button("Rescan") { model?.rescan() }
                .keyboardShortcut("r")
                .disabled(model?.tree == nil || model?.isScanning == true)
            Button("Stop") { model?.stopScan() }
                .keyboardShortcut(".")
                .disabled(model?.isScanning != true)
        }

        CommandGroup(replacing: .help) {
            Button("Filelight Help") {
                NSWorkspace.shared.open(URL(string: "https://github.com/clover0442/filelight-mac#readme")!)
            }
        }
    }

    /// The selection, or with `includingShownFolder` the folder shown when nothing is selected.
    private func targetURLs(includingShownFolder: Bool) -> [URL]? {
        guard let model, let tree = model.tree else { return nil }
        if let node = model.selection { return [tree.url(node)] }
        if includingShownFolder, let url = model.currentURL { return [url] }
        return nil
    }
}
