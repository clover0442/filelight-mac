// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import FilelightCore
import SwiftUI
import UniformTypeIdentifiers

/// One window: places on the left, the map in the middle, the inspector on the right.
struct ContentView: View {
    @State private var model = AppModel()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView(model: model, isChoosingFolder: $model.isChoosingFolder)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            DetailView(model: model)
                .inspector(isPresented: $model.isInspectorPresented) {
                    InspectorView(model: model)
                        .inspectorColumnWidth(min: 250, ideal: 290, max: 440)
                }
        }
        .background(WindowFitter())
        .navigationTitle(model.windowTitle)
        .navigationSubtitle(subtitle)
        .toolbar { MainToolbar(model: model) }
        .focusedSceneValue(\.appModel, model)
        .fileImporter(isPresented: $model.isChoosingFolder, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { model.open(url) }
        }
        .fileDialogConfirmationLabel(Text("Scan"))
        .sheet(isPresented: $model.isFullDiskAccessSheetPresented) {
            FullDiskAccessView(model: model)
        }
        .alert(model.alert?.title ?? "", isPresented: Binding(
            get: { model.alert != nil },
            set: { if !$0 { model.alert = nil } }
        ), presenting: model.alert) { _ in
            Button("OK") { model.alert = nil }
        } message: { alert in
            Text(alert.message)
        }
        .alert(deletionTitle, isPresented: Binding(
            get: { model.pendingPermanentDeletion != nil },
            set: { if !$0 { model.pendingPermanentDeletion = nil } }
        )) {
            Button("Delete", role: .destructive) { model.confirmPermanentDeletion() }
            Button("Cancel", role: .cancel) { model.pendingPermanentDeletion = nil }
        } message: {
            Text("This item will be deleted immediately. You can’t undo this action.")
        }
        .onAppear(perform: appeared)
        .onChange(of: activeState, initial: true) { _, state in
            if state == .key { model.coordinator.windowBecameKey(model) }
        }
        .onDisappear { model.stopScan() }
    }

    private var subtitle: String {
        guard model.phase == .ready, let tree = model.tree, let current = model.current else { return "" }
        return Format.bytes(tree.size(current))
    }

    private var deletionTitle: String {
        guard let paths = model.pendingPermanentDeletion else { return "" }
        if paths.count == 1, let path = paths.first {
            return String(localized: "Delete “\((path as NSString).lastPathComponent)” immediately?")
        }
        return String(localized: "Delete \(paths.count) items immediately?")
    }

    private func appeared() {
        let coordinator = model.coordinator
        coordinator.openWindow = openWindow
        if let url = coordinator.claimPendingOpen() {
            model.open(url)
        }
        let preferences = model.preferences
        if !preferences.didShowFullDiskAccessIntro, Permissions.fullDiskAccessStatus() == .denied {
            model.isFullDiskAccessSheetPresented = true
        }
    }
}

/// The middle column: empty, scanning, failed or the map.
struct DetailView: View {
    let model: AppModel

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.phase {
            case .empty:
                EmptyStateView(model: model, isChoosingFolder: $model.isChoosingFolder)
            case .scanning:
                ScanningView(model: model)
            case let .failed(failure):
                LoadFailureView(model: model, failure: failure, isChoosingFolder: $model.isChoosingFolder)
            case .ready:
                MapContainer(model: model)
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        // Dropping a folder on the window scans it (upstream DropperItem).
        .dropDestination(for: URL.self) { urls, _ in
            guard let folder = urls.first(where: { $0.isFileURL && SidebarView.isFolder($0) }) else { return false }
            model.open(folder)
            return true
        }
    }
}

struct MainToolbar: ToolbarContent {
    let model: AppModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                model.goBack()
            } label: {
                Label("Back", systemImage: "chevron.backward")
            }
            .help(Text("Show the previous folder"))
            .disabled(!model.canGoBack)
            Button {
                model.goForward()
            } label: {
                Label("Forward", systemImage: "chevron.forward")
            }
            .help(Text("Show the next folder"))
            .disabled(!model.canGoForward)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isScanning {
                Button {
                    model.stopScan()
                } label: {
                    Label("Stop", systemImage: "xmark")
                }
                .help(Text("Stop scanning"))
            } else {
                Button {
                    model.rescan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .help(Text("Scan this location again"))
                .disabled(model.tree == nil)
            }
            Button {
                model.isInspectorPresented.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help(Text(model.isInspectorPresented ? "Hide the inspector" : "Show the inspector"))
        }
    }
}
