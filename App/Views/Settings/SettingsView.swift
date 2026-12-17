// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import FilelightCore
import SwiftUI
import UniformTypeIdentifiers

/// Upstream SettingsPage (scanning and appearance), as a Mac Settings window.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                // SwiftUI gave the grouped form about 370 points, so the window opened scrolled and
                // hid the last section. This fits all of it and still fits a 1024 by 768 screen.
                .frame(minHeight: 520)
                .tabItem { Label("General", systemImage: "gearshape") }
            AppearanceSettings()
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
        }
        .frame(width: 500)
    }
}

struct GeneralSettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var selectedExclusion: String?
    @State private var isChoosingExclusion = false
    /// Read again whenever the app becomes active, such as on return from System Settings.
    @State private var fullDiskAccess = Permissions.fullDiskAccessStatus()
    private let terminals = FileActions.terminalApplications()

    var body: some View {
        Form {
            Section {
                Toggle("Scan other volumes mounted inside the folder", isOn: $preferences.scanAcrossMounts)
                Toggle("Scan network volumes", isOn: $preferences.scanRemoteMounts)
                LabeledContent("Full Disk Access") {
                    HStack(spacing: 10) {
                        switch fullDiskAccess {
                        case .granted: Text("On")
                        case .denied: Text("Off")
                        case .unknown: Text("Unknown")
                        }
                        Button("Open Privacy & Security…") { Permissions.openFullDiskAccessSettings() }
                    }
                }
            } header: {
                Text("Scanning")
            } footer: {
                Text("When scanning the startup disk, Filelight never counts the Data volume twice.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Excluded Folders") {
                List(selection: $selectedExclusion) {
                    ForEach(preferences.skipList, id: \.self) { path in
                        Text(Format.abbreviatedPath(path))
                            .tag(path)
                    }
                }
                .frame(minHeight: 110)
                HStack(spacing: 0) {
                    Button {
                        isChoosingExclusion = true
                    } label: {
                        Image(systemName: "plus").frame(width: 20, height: 16)
                    }
                    .accessibilityLabel(Text("Add Folder"))
                    Button {
                        if let selectedExclusion {
                            preferences.skipList.removeAll { $0 == selectedExclusion }
                            self.selectedExclusion = nil
                        }
                    } label: {
                        Image(systemName: "minus").frame(width: 20, height: 16)
                    }
                    .disabled(selectedExclusion == nil)
                    .accessibilityLabel(Text("Remove Folder"))
                    Spacer()
                    Button("Restore Defaults") { preferences.skipList = ScanPlanner.defaultSkipList }
                }
                .buttonStyle(.borderless)
            }

            if !terminals.isEmpty {
                Section("Open in Terminal") {
                    Picker("Application", selection: $preferences.terminalApplication) {
                        ForEach(terminals, id: \.bundleIdentifier) { terminal in
                            Text(terminal.name).tag(terminal.bundleIdentifier)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fullDiskAccess = Permissions.fullDiskAccessStatus()
        }
        .fileImporter(isPresented: $isChoosingExclusion, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result {
                preferences.exclude(url.path(percentEncoded: false))
            }
        }
    }
}

struct AppearanceSettings: View {
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        Form {
            Section {
                Picker("Colours", selection: $preferences.scheme) {
                    Text("Rainbow").tag(FilelightCore.ColorScheme.rainbow)
                    Text("Accent Colour").tag(FilelightCore.ColorScheme.accent)
                    Text("High Contrast").tag(FilelightCore.ColorScheme.highContrast)
                }
                .pickerStyle(.radioGroup)
                LabeledContent("Contrast") {
                    Slider(value: Binding(
                        get: { Double(preferences.contrast) },
                        set: { preferences.contrast = Int($0.rounded()) }
                    ), in: 0 ... 100) {
                        Text("Contrast")
                    } minimumValueLabel: {
                        Text("Low")
                    } maximumValueLabel: {
                        Text("High")
                    }
                    .labelsHidden()
                }
            } footer: {
                Text("High Contrast is also used whenever Increase Contrast is on in Accessibility settings.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Map") {
                Toggle("Group small files in every ring", isOn: $preferences.showSmallFiles)
                Stepper(value: $preferences.defaultRingDepth, in: Preferences.ringDepthRange) {
                    LabeledContent("Rings in new windows", value: "\(preferences.defaultRingDepth + 1)")
                }
            }
        }
        .formStyle(.grouped)
    }
}
