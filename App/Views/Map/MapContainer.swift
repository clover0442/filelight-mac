// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import FilelightCore
import SwiftUI

/// The map with its floating controls: centre disc, hover card, ring buttons and status capsule.
struct MapContainer: View {
    let model: AppModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @State private var pointer: CGPoint?
    /// A menu is open (the context menu or the menu bar): the pointer no longer means hover.
    @State private var isMenuOpen = false

    private var preferences: Preferences { model.preferences }

    var body: some View {
        GeometryReader { proxy in
            let rect = Self.mapRect(in: proxy.size)
            if let tree = model.tree,
               let layout = model.layout(side: min(rect.width, rect.height), colors: colorSettings) {
                let geometry = MapGeometry(rect: rect, ringCount: layout.map.rings.count)
                ZStack(alignment: .topLeading) {
                    RadialMapView(model: model, tree: tree, layout: layout, geometry: geometry, pointer: $pointer)
                    CentreDisc(model: model, tree: tree, map: layout.map, geometry: geometry)
                }
                .id(model.current)
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .scale(scale: 0.96)))
                .overlay(alignment: .topLeading) {
                    if !isMenuOpen, let pointer, let item = model.hovered, item != .centre {
                        HoverCard(model: model, tree: tree, map: layout.map, item: item)
                            .offset(Self.cardOffset(pointer: pointer, in: proxy.size))
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3), value: model.current)
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            isMenuOpen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            isMenuOpen = false
        }
        .overlay(alignment: .bottom) {
            // One row, so the capsule never runs under the ring buttons; a hidden copy of the
            // buttons on the leading side keeps the capsule centred under the map.
            HStack(spacing: 12) {
                RingControls(model: model)
                    .hidden()
                    .accessibilityHidden(true)
                StatusCapsule(model: model)
                    .frame(maxWidth: .infinity)
                RingControls(model: model)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
    }

    /// Room for the floating controls along the bottom edge.
    static func mapRect(in size: CGSize) -> CGRect {
        CGRect(x: 20, y: 16, width: max(size.width - 40, 0), height: max(size.height - 16 - 64, 0))
    }

    static let cardSize = CGSize(width: 260, height: 104)

    static func cardOffset(pointer: CGPoint, in size: CGSize) -> CGSize {
        var x = pointer.x + 18
        var y = pointer.y + 18
        if x + cardSize.width > size.width - 8 { x = pointer.x - cardSize.width - 12 }
        if y + cardSize.height > size.height - 8 { y = pointer.y - cardSize.height - 12 }
        return CGSize(width: max(8, x), height: max(8, y))
    }

    private var colorSettings: ColorSettings {
        let scheme: FilelightCore.ColorScheme = systemContrast == .increased ? .highContrast : preferences.scheme
        var settings = ColorSettings.standard(scheme: scheme, contrast: preferences.contrast, dark: colorScheme == .dark)
        if scheme == .accent {
            // Upstream's KDE scheme: a gradient from the highlight colour to the window colour.
            settings.accentStart = rgb(Color.accentColor)
            settings.accentEnd = rgb(Color(nsColor: .windowBackgroundColor))
        }
        return settings
    }

    private func rgb(_ color: Color) -> RGB {
        let resolved = color.resolve(in: environment)
        func channel(_ value: Float) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return RGB(red: channel(resolved.red), green: channel(resolved.green), blue: channel(resolved.blue))
    }
}

/// The folder being shown; click to go to the enclosing folder (upstream's centre circle).
struct CentreDisc: View {
    let model: AppModel
    let tree: FileTree
    let map: RadialMap
    let geometry: MapGeometry

    var body: some View {
        let radius = max(geometry.centreRadius - 3, 8)
        Button {
            model.goUp()
        } label: {
            VStack(spacing: 2) {
                Text(Format.bytes(map.rootSize))
                    .font(.headline)
                    .monospacedDigit()
                if radius > 44 {
                    Text(tree.displayName(map.root))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .minimumScaleFactor(0.5)
            .padding(radius * 0.3)
            .frame(width: radius * 2, height: radius * 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassSurface(in: Circle(), interactive: true, fallback: .thickMaterial)
        .disabled(!model.canGoUp)
        .help(Text("Go to the enclosing folder"))
        .onHover { inside in
            if inside { model.hovered = .centre } else if model.hovered == .centre { model.hovered = nil }
        }
        .contextMenu {
            MapItemContextMenu(model: model, tree: tree, item: .centre)
        }
        .position(geometry.centre)
        .accessibilityLabel(Text("Enclosing folder"))
        .accessibilityValue(Text("\(tree.displayName(map.root)), \(Format.bytes(map.rootSize))"))
        .accessibilityIdentifier("CentreDisc")
    }
}

/// Details of the segment under the pointer (upstream's tooltip).
struct HoverCard: View {
    let model: AppModel
    let tree: FileTree
    let map: RadialMap
    let item: MapItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch item {
            case let .node(node):
                Text(tree.name(node))
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.middle)
                sizeLine(tree.size(node))
                if tree.isDirectory(node) {
                    Text(Format.items(tree.descendantCount(node)))
                        .foregroundStyle(.secondary)
                    if tree.flags(node).contains(.excluded) {
                        Text("Excluded from scans").foregroundStyle(.secondary)
                    }
                } else if tree.flags(node).contains(.dataless) {
                    Text("Not downloaded").foregroundStyle(.secondary)
                }
            case let .filesGroup(_, count, size):
                Text("\(count) small items")
                    .font(.headline)
                sizeLine(size)
                if count > 0 {
                    Text("Average \(Format.bytes(size / UInt64(count)))")
                        .foregroundStyle(.secondary)
                }
            case .centre:
                EmptyView()
            }
        }
        .font(.callout)
        .padding(12)
        .frame(width: MapContainer.cardSize.width, alignment: .leading)
        .glassSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("HoverCard")
    }

    private func sizeLine(_ size: UInt64) -> some View {
        HStack(spacing: 6) {
            Text(Format.bytes(size)).monospacedDigit()
            Text(Format.percent(size, of: map.rootSize))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// Fewer and more rings (upstream Zoom Out / Zoom In), floating at the map's corner.
struct RingControls: View {
    let model: AppModel

    var body: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    model.fewerRings()
                } label: {
                    Label("Fewer Rings", systemImage: "minus")
                }
                .disabled(!model.canShowFewerRings || model.phase != .ready)
                .help(Text("Fewer Rings (⌘−)"))
                Button {
                    model.moreRings()
                } label: {
                    Label("More Rings", systemImage: "plus")
                }
                .disabled(!model.canShowMoreRings || model.phase != .ready)
                .help(Text("More Rings (⌘+)"))
            }
            .labelStyle(.iconOnly)
            .controlSize(.large)
            .glassButtonStyle()
        }
    }
}
