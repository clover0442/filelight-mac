// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import SwiftUI

/// Shown before anything is scanned (upstream's overview page, reduced to its actions).
struct EmptyStateView: View {
    let model: AppModel
    @Binding var isChoosingFolder: Bool

    var body: some View {
        ContentUnavailableView {
            Label("Choose a Location to Scan", systemImage: "chart.pie")
        } description: {
            Text("Filelight shows which folders take up the most space, as rings of segments.")
        } actions: {
            VStack(spacing: 10) {
                Button("Scan Home Folder") { model.open(path: NSHomeDirectory()) }
                    .glassButtonStyle(prominent: true)
                    .keyboardShortcut(.defaultAction)
                HStack {
                    Button("Scan Startup Disk") { model.open(path: "/") }
                    Button("Choose Folder…") { isChoosingFolder = true }
                }
                .glassButtonStyle()
            }
            .controlSize(.large)
        }
        .accessibilityIdentifier("EmptyState")
    }
}

/// Live progress (upstream's "Files: N" timer text) with a Stop button.
struct ScanningView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Scanning “\(Self.name(model.scanningPath))”…")
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(Format.count(model.progress.files)) files · \(Format.bytes(model.progress.bytes))")
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            Text(Format.abbreviatedPath(model.progress.currentPath))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 340)
            Button("Stop") { model.stopScan() }
                .glassButtonStyle()
                .keyboardShortcut(.cancelAction)
        }
        .padding(28)
        .frame(width: 400)
        .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ScanProgress")
    }

    static func name(_ path: String?) -> String {
        guard let path else { return "" }
        return path == "/" ? FileManager.default.displayName(atPath: "/") : (path as NSString).lastPathComponent
    }
}

/// Upstream `openUrlFailed`: the folder couldn't be opened.
struct LoadFailureView: View {
    let model: AppModel
    let failure: AppModel.LoadFailure
    @Binding var isChoosingFolder: Bool

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(explanation)
        } actions: {
            HStack {
                if failure.reason == .permissionDenied {
                    Button("Allow Full Disk Access…") { model.isFullDiskAccessSheetPresented = true }
                        .glassButtonStyle(prominent: true)
                }
                if model.canGoBack {
                    Button("Back") { model.goBack() }
                        .glassButtonStyle()
                }
                Button("Choose Another Folder…") { isChoosingFolder = true }
                    .glassButtonStyle()
            }
            .controlSize(.large)
        }
    }

    private var name: String { Format.abbreviatedPath(failure.path) }

    private var title: String {
        switch failure.reason {
        case .notFound: String(localized: "Folder Not Found")
        case .notAFolder: String(localized: "Not a Folder")
        case .permissionDenied: String(localized: "Can’t Read This Folder")
        case .other: String(localized: "Can’t Open This Folder")
        }
    }

    private var explanation: String {
        switch failure.reason {
        case .notFound:
            String(localized: "“\(name)” doesn’t exist. It may have been moved or deleted.")
        case .notAFolder:
            String(localized: "“\(name)” is a file. Choose a folder to see what it contains.")
        case .permissionDenied:
            String(localized: "macOS doesn’t allow Filelight to read “\(name)”. Full Disk Access lets Filelight measure protected folders.")
        case let .other(code):
            String(localized: "“\(name)” couldn’t be opened: \(String(cString: strerror(code))).")
        }
    }

    private var symbol: String {
        switch failure.reason {
        case .notFound: "questionmark.folder"
        case .notAFolder: "doc"
        case .permissionDenied: "lock"
        case .other: "exclamationmark.triangle"
        }
    }
}
