// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import Accessibility
import AppKit
import FilelightCore
import SwiftUI

/// The rings, drawn in one Core Graphics pass, with pointer and keyboard interaction.
/// Replaces upstream's one-QML-Shape-per-segment map and its linear hit testing.
struct RadialMapView: View {
    let model: AppModel
    let tree: FileTree
    let layout: AppModel.LayoutResult
    let geometry: MapGeometry
    /// Where the pointer is, for the hover card.
    @Binding var pointer: CGPoint?

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorScheme) private var colorScheme
    /// The item the context menu acts on: the last one under the pointer.
    @State private var menuTarget: MapItem?
    @FocusState private var isFocused: Bool

    private var map: RadialMap { layout.map }

    var body: some View {
        let renderer = MapRenderer(
            map: map, colors: layout.colors, geometry: geometry,
            highlighted: highlightedReference,
            selected: Set(model.selectedNodes.compactMap { map.reference(for: $0) }),
            differentiateWithoutColor: differentiateWithoutColor, isDark: colorScheme == .dark
        )
        // Drawn by an AppKit view behind a clear SwiftUI layer that takes all the interaction.
        // Not a SwiftUI Canvas: Canvas renders through Metal, which aborted on the virtual GPU of
        // the macOS 15 CI runner (and could in a macOS VM); Core Graphics needs no GPU.
        Color.clear
        .background { MapDrawing(renderer: renderer) }
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case let .active(location):
                pointer = location
                let item = item(at: location)
                if model.hovered != item { model.hovered = item }
                if let item { menuTarget = item }
            case .ended:
                pointer = nil
                if model.hovered != nil { model.hovered = nil }
            }
        }
        .onTapGesture(count: 1, coordinateSpace: .local) { location in
            click(at: location)
        }
        .gesture(MagnifyGesture().onEnded { value in
            if value.magnification > 1.15 { model.moreRings() } else if value.magnification < 0.87 { model.fewerRings() }
        })
        .contextMenu {
            if let target = menuTarget {
                MapItemContextMenu(model: model, tree: tree, item: target)
            }
        }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.rightArrow) { moveSelection(by: 1) }
        .onKeyPress(.leftArrow) { moveSelection(by: -1) }
        .onKeyPress(.upArrow) { moveOutward() }
        .onKeyPress(.downArrow) { moveInward() }
        .onKeyPress(.return) { activateSelection() }
        .onKeyPress(.space) { quickLookSelection() }
        .onKeyPress(.escape) {
            guard model.selection != nil else { return .ignored }
            model.selection = nil
            return .handled
        }
        .onAppear { isFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Disk usage map"))
        .accessibilityValue(Text(Format.bytes(map.rootSize)))
        .accessibilityChildren { accessibilityElements }
        .accessibilityChartDescriptor(MapChartDescriptor(
            title: tree.displayName(map.root),
            items: (map.rings.first ?? []).map { (name: accessibilityLabel(for: $0), size: $0.size) }
        ))
        .accessibilityIdentifier("RadialMap")
    }

    // MARK: Drawing

    private var highlightedReference: SegmentReference? {
        switch model.hovered {
        case let .node(node): map.reference(for: node)
        case let .filesGroup(parent, _, _): groupReference(parent: parent)
        case .centre, nil: nil
        }
    }

    private func groupReference(parent: NodeID) -> SegmentReference? {
        for (ring, segments) in map.rings.enumerated() {
            if let index = segments.firstIndex(where: {
                if case let .filesGroup(groupParent, _) = $0.content { return groupParent == parent }
                return false
            }) {
                return SegmentReference(ring: ring, index: index)
            }
        }
        return nil
    }

    // MARK: Pointer

    private func item(at location: CGPoint) -> MapItem? {
        switch geometry.hit(location) {
        case .centre:
            return .centre
        case .outside:
            return nil
        case let .ring(ring, angle):
            guard let reference = map.segment(ring: ring, angle: angle) else { return nil }
            return Self.item(for: map[reference])
        }
    }

    static func item(for segment: RadialSegment) -> MapItem {
        switch segment.content {
        case let .node(node): .node(node)
        case let .filesGroup(parent, count): .filesGroup(parent: parent, count: count, size: segment.size)
        }
    }

    /// Upstream: a click on a folder zooms in, on the centre goes up. Files open on double-click
    /// here (Mac convention) rather than on a single click.
    private func click(at location: CGPoint) {
        isFocused = true
        let clickCount = NSApp.currentEvent?.clickCount ?? 1
        switch item(at: location) {
        case .centre:
            if clickCount == 1 { model.goUp() }
        case let .node(node):
            if tree.isDirectory(node) {
                if clickCount == 1 { model.zoom(into: node) }
            } else if clickCount >= 2 {
                FileActions.open(tree.url(node))
            } else {
                model.selection = node
            }
        case .filesGroup, nil:
            model.selection = nil
        }
    }

    // MARK: Keyboard

    private var selectedReference: SegmentReference? {
        model.selection.flatMap { map.reference(for: $0) }.flatMap { map[$0].node == model.selection ? $0 : nil }
    }

    private func select(_ reference: SegmentReference) {
        if let node = map[reference].node { model.selection = node }
    }

    private func firstNodeReference(ring: Int) -> SegmentReference? {
        guard map.rings.indices.contains(ring) else { return nil }
        return map.rings[ring].firstIndex { $0.node != nil }.map { SegmentReference(ring: ring, index: $0) }
    }

    private func moveSelection(by step: Int) -> KeyPress.Result {
        guard let current = selectedReference else {
            if let first = firstNodeReference(ring: 0) { select(first); return .handled }
            return .ignored
        }
        let ring = map.rings[current.ring]
        var index = current.index
        for _ in 0 ..< ring.count {
            index = (index + step + ring.count) % ring.count
            if ring[index].node != nil {
                select(SegmentReference(ring: current.ring, index: index))
                break
            }
        }
        return .handled
    }

    /// Up arrow: the first drawn child of the selected folder.
    private func moveOutward() -> KeyPress.Result {
        guard let current = selectedReference else {
            if let first = firstNodeReference(ring: 0) { select(first); return .handled }
            return .ignored
        }
        let parent = map[current]
        let next = current.ring + 1
        guard map.rings.indices.contains(next),
              let index = map.rings[next].firstIndex(where: { $0.node != nil && $0.start >= parent.start - 0.001 && $0.start < parent.end })
        else { return .handled }
        select(SegmentReference(ring: next, index: index))
        return .handled
    }

    /// Down arrow: the folder containing the selection, or nothing from the first ring.
    private func moveInward() -> KeyPress.Result {
        guard let current = selectedReference else { return .ignored }
        guard current.ring > 0 else {
            model.selection = nil
            return .handled
        }
        let segment = map[current]
        if let parent = map.segment(ring: current.ring - 1, angle: segment.start + segment.length / 2) {
            select(parent)
        }
        return .handled
    }

    private func activateSelection() -> KeyPress.Result {
        guard let node = model.selection else { return .ignored }
        if tree.isDirectory(node) {
            model.zoom(into: node)
        } else {
            FileActions.open(tree.url(node))
        }
        return .handled
    }

    private func quickLookSelection() -> KeyPress.Result {
        guard let node = model.selection else { return .ignored }
        QuickLook.shared.toggle([tree.url(node)])
        return .handled
    }

    // MARK: Accessibility

    /// One element per segment of the first two rings (VoiceOver users drill in to go deeper;
    /// the inspector list is the linear alternative).
    @ViewBuilder
    private var accessibilityElements: some View {
        let segments = map.rings.prefix(2).joined().prefix(300).map { $0 }
        ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
            let point = geometry.midpoint(of: segment)
            Rectangle()
                .frame(width: 8, height: 8)
                .position(point)
                .accessibilityLabel(Text(accessibilityLabel(for: segment)))
                .accessibilityValue(Text("\(Format.bytes(segment.size)), \(Format.percent(segment.size, of: map.rootSize))"))
                .accessibilityAddTraits(segment.isFolder ? .isButton : [])
                .accessibilityAction {
                    if let node = segment.node, segment.isFolder { model.zoom(into: node) }
                }
        }
    }

    private func accessibilityLabel(for segment: RadialSegment) -> String {
        switch segment.content {
        case let .node(node):
            let name = tree.name(node)
            return segment.isFolder ? String(localized: "Folder \(name)") : name
        case let .filesGroup(_, count):
            return String(localized: "\(count) small items")
        }
    }
}

/// Audio Graphs for VoiceOver: the shown folder's first ring as a bar chart of sizes.
struct MapChartDescriptor: AXChartDescriptorRepresentable {
    let title: String
    let items: [(name: String, size: UInt64)]

    func makeChartDescriptor() -> AXChartDescriptor {
        let largest = Double(items.map(\.size).max() ?? 0)
        let xAxis = AXCategoricalDataAxisDescriptor(title: String(localized: "Item"), categoryOrder: items.map(\.name))
        let yAxis = AXNumericDataAxisDescriptor(title: String(localized: "Size on disk"), range: 0 ... max(largest, 1),
                                                gridlinePositions: []) { value in
            Format.bytes(UInt64(max(value, 0)))
        }
        let series = AXDataSeriesDescriptor(name: title, isContinuous: false,
                                            dataPoints: items.map { AXDataPoint(x: $0.name, y: Double($0.size)) })
        return AXChartDescriptor(title: title,
                                 summary: String(localized: "The largest items in \(title), by size on disk."),
                                 xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: [series])
    }
}

/// Everything needed to draw one frame, as plain values.
struct MapRenderer {
    let map: RadialMap
    let colors: [[SegmentColor]]
    let geometry: MapGeometry
    let highlighted: SegmentReference?
    let selected: Set<SegmentReference>
    let differentiateWithoutColor: Bool
    let isDark: Bool

    /// Draws into a flipped context (origin top left, as in SwiftUI). Dynamic system colours
    /// resolve against the current drawing appearance, which AppKit sets for `draw(_:)`.
    func draw(in context: CGContext) {
        let outlineWidth: CGFloat = differentiateWithoutColor ? 1.5 : 1
        let gap = NSColor.windowBackgroundColor.cgColor
        context.setLineJoin(.miter)
        for (ring, segments) in map.rings.enumerated() {
            for (index, segment) in segments.enumerated() {
                let path = geometry.path(for: segment).cgPath
                let segmentColors = colors[ring][index]
                var fill = segmentColors.fill
                if SegmentReference(ring: ring, index: index) == highlighted {
                    fill.value = Int(Double(fill.value) * (isDark ? 0.75 : 0.85))
                }
                context.addPath(path)
                context.setFillColor(Self.color(fill))
                context.fillPath()
                context.addPath(path)
                context.setStrokeColor(differentiateWithoutColor ? Self.color(segmentColors.outline) : gap)
                context.setLineWidth(outlineWidth)
                context.strokePath()
                // Upstream marks every folder in the outermost ring; only mark ones with content.
                if segment.hasHiddenChildren, segment.isFolder, segment.size > 0 {
                    context.addPath(geometry.hiddenContentMarker(for: segment).cgPath)
                    context.setStrokeColor(Self.color(segmentColors.outline, alpha: 0.6))
                    context.setLineWidth(max(1.5, geometry.unit * 0.05))
                    context.setLineCap(.butt)
                    context.strokePath()
                }
            }
        }
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(2.5)
        context.setLineJoin(.round)
        for selected in selected where map.rings.indices.contains(selected.ring)
            && map.rings[selected.ring].indices.contains(selected.index) {
            context.addPath(geometry.path(for: map[selected]).cgPath)
            context.strokePath()
        }
    }

    static func color(_ hsv: HSV, alpha: CGFloat = 1) -> CGColor {
        let unit = hsv.unitComponents
        return NSColor(colorSpace: .sRGB, hue: unit.hue, saturation: unit.saturation, brightness: unit.brightness,
                       alpha: alpha).cgColor
    }
}

/// Shows a `MapRenderer`'s drawing. Purely visual: it takes no mouse events and has no
/// accessibility of its own; the SwiftUI view in front of it handles both.
struct MapDrawing: NSViewRepresentable {
    let renderer: MapRenderer

    func makeNSView(context: Context) -> MapDrawingView {
        MapDrawingView()
    }

    func updateNSView(_ view: MapDrawingView, context: Context) {
        view.renderer = renderer
        view.needsDisplay = true
    }
}

final class MapDrawingView: NSView {
    var renderer: MapRenderer?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let renderer, let context = NSGraphicsContext.current?.cgContext else { return }
        renderer.draw(in: context)
    }
}
