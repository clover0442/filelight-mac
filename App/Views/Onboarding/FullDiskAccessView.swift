// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import SwiftUI

/// Explains Full Disk Access and opens the right Settings pane. Shown on first launch and
/// when a scan meets folders macOS protects.
struct FullDiskAccessView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var status = Permissions.fullDiskAccessStatus()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: status == .granted ? "checkmark.shield.fill" : "lock.shield")
                    .font(.system(size: 40))
                    .foregroundStyle(status == .granted ? Color.green : Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(status == .granted ? "Full Disk Access Is On" : "Allow Full Disk Access")
                        .font(.title2.weight(.semibold))
                    Text("macOS protects some folders, such as Mail, Messages, Safari and other apps’ data, even from apps you run yourself. Without Full Disk Access, Filelight skips them and the sizes it shows are smaller than the space actually used.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if status != .granted {
                VStack(alignment: .leading, spacing: 6) {
                    Text("To allow it:").font(.headline)
                    Text("1. Click Open Privacy & Security.")
                    Text("2. Turn on Filelight in the Full Disk Access list. If it isn’t listed, click +, then choose Filelight in Applications.")
                    Text("3. Come back to Filelight and rescan.")
                }
                .fixedSize(horizontal: false, vertical: true)
                Text("Filelight only reads file sizes and names. It never reads file contents or sends anything anywhere.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if status == .granted {
                    if model.tree != nil {
                        Button("Rescan") {
                            close()
                            model.rescan()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                    Button("Done") { close() }
                        .keyboardShortcut(model.tree == nil ? .defaultAction : .cancelAction)
                } else {
                    Button("Not Now") { close() }
                        .keyboardShortcut(.cancelAction)
                    Button("Open Privacy & Security") { Permissions.openFullDiskAccessSettings() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = Permissions.fullDiskAccessStatus()
        }
        .accessibilityIdentifier("FullDiskAccessSheet")
    }

    private func close() {
        model.preferences.didShowFullDiskAccessIntro = true
        dismiss()
    }
}
