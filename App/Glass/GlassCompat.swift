// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import SwiftUI

// Liquid Glass on macOS 26 and later, materials on macOS 14 and 15. This is the only file that
// calls the glass APIs, so every use goes through the availability check.
//
// Glass is for controls that float over the map (centre disc, ring controls, hover card, scan
// progress, status capsule), never for the map's segments or the inspector's rows.

extension View {
    /// A floating surface: glass where available, otherwise `fallback` material.
    @ViewBuilder
    func glassSurface(in shape: some Shape, interactive: Bool = false,
                      fallback: Material = .regularMaterial) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(fallback, in: shape)
        }
    }

    /// `.glass` / `.glassProminent` buttons, or `.bordered` / `.borderedProminent` before macOS 26.
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }
}

/// Groups nearby glass shapes so they blend and morph together (`GlassEffectContainer`).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat?
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

enum GlassSupport {
    static var isAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }
}
