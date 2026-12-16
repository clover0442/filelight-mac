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
    private let terminals = FileActions.terminalApplications()

    var body: some View {
        Form {
            Section {
                Toggle("Scan other volumes mounted inside the folder", isOn: $preferences.scanAcrossMounts)
                Toggle("Scan network volumes", isOn: $preferences.scanRemoteMounts)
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

            Section("Full Disk Access") {
                LabeledContent("Status") {
                    Text(Permissions.fullDiskAccessStatus() == .granted ? "On" : "Off")
                }
                Button("Open Privacy & Security…") { Permissions.openFullDiskAccessSettings() }
            }
        }
        .formStyle(.grouped)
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
