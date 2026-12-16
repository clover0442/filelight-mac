// SPDX-FileCopyrightText: 2003-2004 Max Howell <max.howell@methylblue.com>
// SPDX-FileCopyrightText: 2008-2009 Martin Sandsmark <martin.sandsmark@kde.org>
// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Port of upstream src/radialMap/map.cpp: Map::make, findVisibleDepth, setRingBreadth, build,
// and the FilesGroup segment.
//
// Angles use upstream's unit, 1/16 of a degree (a full circle is 5760), measured
// counter-clockwise from 3 o'clock like QPainter::drawPie. Two deliberate differences from
// upstream, both kept out of `.legacy` mode so it can be checked against the original code:
// - `.precise` keeps fractional angles. Upstream truncates every segment to whole 1/16 degrees,
//   so gaps accumulate around a ring.
// - Thresholds are 64-bit. Upstream stores the size limits and the minimum folder size in
//   32-bit `uint`, which overflows for trees above about 1 TB and stops hiding tiny segments.

public enum RadialLayout {
    /// A full circle in upstream units (QPainter's 1/16 degree).
    public static let fullCircle: Double = 5760
    public static let minimumRingBreadth = 20 // MIN_RING_BREADTH
    public static let maximumRingBreadth = 60 // MAX_RING_BREADTH
    public static let defaultRingDepth = 4 // DEFAULT_RING_DEPTH
    public static let minimumRingDepth = 0 // MIN_RING_DEPTH

    public enum AngleMode: Sendable, Hashable {
        /// Whole 1/16 degrees, exactly as upstream.
        case legacy
        /// Fractional angles.
        case precise
    }

    public struct Parameters: Sendable, Hashable {
        /// Rings beyond the root's children (upstream `Config::defaultRingDepth`).
        public var requestedDepth: Int
        /// Upstream `m_rect.height()`: the map's side in points after subtracting the label
        /// margin. Larger maps hide fewer small segments. Upstream's QML version never called
        /// `Map::resize`, so it was always ``upstreamMapHeight``.
        public var mapHeight: Double
        /// Upstream `MAP_2MARGIN`, derived from the font height (40 for a 17 px font).
        public var margin: Double
        /// Upstream `Config::showSmallFiles`: group hidden items at every depth, not only the first.
        public var showSmallFiles: Bool
        public var angles: AngleMode

        public init(requestedDepth: Int = RadialLayout.defaultRingDepth, mapHeight: Double = RadialLayout.upstreamMapHeight,
                    margin: Double = RadialLayout.upstreamMargin, showSmallFiles: Bool = false, angles: AngleMode = .precise) {
            self.requestedDepth = requestedDepth
            self.mapHeight = mapHeight
            self.margin = margin
            self.showSmallFiles = showSmallFiles
            self.angles = angles
        }
    }

    /// What upstream's QML app always used: `Map::resize(QRectF())` clamps to
    /// `MIN_RING_BREADTH * 2 * (DEFAULT_RING_DEPTH + 2)`.
    public static let upstreamMapHeight: Double = Double(minimumRingBreadth * 2 * (defaultRingDepth + 2))
    public static let upstreamMargin: Double = 40

    /// Upstream `Map::resize`: the map height for a view whose shorter side is `side` points.
    public static func mapHeight(forViewSide side: Double, margin: Double = upstreamMargin,
                                 visibleDepth: Int = defaultRingDepth) -> Double {
        max(side - margin, Double(minimumRingBreadth * 2 * (visibleDepth + 2)))
    }

    /// Lays out the rings for `root` (any folder of `tree`).
    public static func make(tree: FileTree, root: NodeID, parameters: Parameters = Parameters()) -> RadialMap {
        let rootSize = tree.size(root)
        let height = parameters.mapHeight

        // m_minSize = (tree->size() * 3) / (PI * height() - MAP_2MARGIN)
        let minSizeDouble = (Double(rootSize) * 3) / (Double.pi * height - parameters.margin)
        let minSize = minSizeDouble > 0 ? UInt64(minSizeDouble) : 0

        let visibleDepth = findVisibleDepth(tree: tree, root: root, minSize: minSize,
                                            stopDepth: max(0, parameters.requestedDepth))

        // setRingBreadth(): an int, truncated, then bounded.
        let breadth = Int((height - parameters.margin) / Double(2 * visibleDepth + 4))
        let ringBreadth = min(max(breadth, minimumRingBreadth), maximumRingBreadth)

        // m_limits[depth] = size / (pi * 4 * breadth * (depth + 1))
        let pi2B = Double.pi * 4 * Double(ringBreadth)
        let limits: [UInt64] = (0 ... visibleDepth).map { depth in
            let limit = Double(rootSize) / (pi2B * Double(depth + 1))
            return limit > 0 ? UInt64(limit) : 0
        }

        var builder = Builder(tree: tree, rootSize: rootSize, limits: limits, visibleDepth: visibleDepth,
                              showSmallFiles: parameters.showSmallFiles, angles: parameters.angles)
        builder.rings = Array(repeating: [], count: visibleDepth + 1)
        _ = builder.build(directory: root, depth: 0, start: 0, end: fullCircle)

        return RadialMap(root: root, rootSize: rootSize, visibleDepth: visibleDepth, ringBreadth: ringBreadth,
                         rings: builder.rings, groupOfHiddenChild: builder.groupOfHiddenChild)
    }

    /// Upstream `findVisibleDepth`: how deep folders bigger than `minSize` go, capped at
    /// `stopDepth`. Like upstream, it does not check that anything at that depth is visible.
    static func findVisibleDepth(tree: FileTree, root: NodeID, minSize: UInt64, stopDepth: Int) -> Int {
        var visibleDepth = 0
        func visit(_ directory: NodeID, _ currentDepth: Int) {
            if visibleDepth < currentDepth { visibleDepth = currentDepth }
            if visibleDepth >= stopDepth { return }
            for child in tree.children(directory) where tree.isDirectory(child) && tree.size(child) > minSize {
                visit(child, currentDepth + 1)
            }
        }
        visit(root, 0)
        return visibleDepth
    }

    private struct Builder {
        let tree: FileTree
        let rootSize: UInt64
        let limits: [UInt64]
        let visibleDepth: Int
        let showSmallFiles: Bool
        let angles: AngleMode
        var rings: [[RadialSegment]] = []
        var groupOfHiddenChild: [NodeID: SegmentReference] = [:]

        /// Upstream `Map::build`. Returns whether `directory` has children that were not drawn.
        mutating func build(directory: NodeID, depth: Int, start: Double, end: Double) -> Bool {
            // "Prevent division by zero when calculating angles"
            if tree.descendantCount(directory) == 0 || rootSize == 0 { return false }

            var hiddenSize: UInt64 = 0
            var hiddenCount = 0
            var hiddenChildren: [NodeID] = []
            var position = start

            for child in tree.children(directory) {
                let size = tree.size(child)
                if size < limits[depth] &* 6 {
                    hiddenSize += size
                    hiddenChildren.append(child)
                    if tree.isDirectory(child) { hiddenCount += tree.descendantCount(child) }
                    hiddenCount += 1
                    continue
                }

                var length = Double(fullCircle) * (Double(size) / Double(rootSize))
                if angles == .legacy { length = Double(UInt32(length)) }

                let isFolder = tree.isDirectory(child)
                let index = rings[depth].count
                rings[depth].append(RadialSegment(content: .node(child), depth: depth, start: position, length: length,
                                                  size: size, isFolder: isFolder, hasHiddenChildren: false))
                if isFolder {
                    let hidden: Bool
                    if depth != visibleDepth {
                        hidden = build(directory: child, depth: depth + 1, start: position, end: position + length)
                    } else {
                        hidden = true
                    }
                    rings[depth][index].hasHiddenChildren = hidden
                }
                position += length
            }

            if hiddenCount == tree.descendantCount(directory) && !showSmallFiles { return true }

            if (depth == 0 || showSmallFiles) && hiddenSize >= limits[depth] && hiddenCount > 0 {
                let reference = SegmentReference(ring: depth, index: rings[depth].count)
                rings[depth].append(RadialSegment(content: .filesGroup(parent: directory, itemCount: hiddenCount),
                                                  depth: depth, start: position, length: end - position,
                                                  size: hiddenSize, isFolder: false, hasHiddenChildren: false))
                for child in hiddenChildren { groupOfHiddenChild[child] = reference }
            }
            return false
        }
    }
}

public struct SegmentReference: Hashable, Sendable {
    public let ring: Int
    public let index: Int

    public init(ring: Int, index: Int) {
        self.ring = ring
        self.index = index
    }
}

public struct RadialSegment: Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        case node(NodeID)
        /// Items too small to draw on their own, shown together (upstream `FilesGroup`:
        /// "N files, with an average size of X").
        case filesGroup(parent: NodeID, itemCount: Int)
    }

    public let content: Content
    /// Ring index: 0 holds the root's children.
    public let depth: Int
    /// Start angle in 1/16 degree, counter-clockwise from 3 o'clock.
    public let start: Double
    public let length: Double
    public let size: UInt64
    public let isFolder: Bool
    /// Upstream `m_hasHiddenChildren`: the folder has content that is not drawn.
    public internal(set) var hasHiddenChildren: Bool

    public var end: Double { start + length }
    public var isFilesGroup: Bool {
        if case .filesGroup = content { return true }
        return false
    }

    public var node: NodeID? {
        if case let .node(id) = content { return id }
        return nil
    }

    /// Upstream `Segment::intersects`.
    public func contains(angle: Double) -> Bool { angle >= start && angle < end }
}

/// Upstream's `signature`: the segments of each ring, in angular order.
public struct RadialMap: Sendable {
    public let root: NodeID
    public let rootSize: UInt64
    /// Index of the outermost ring (upstream `m_visibleDepth`).
    public let visibleDepth: Int
    public let ringBreadth: Int
    public let rings: [[RadialSegment]]
    /// Hidden children of a folder that are drawn as part of a files-group segment (upstream
    /// gave them the group's uuid so that hovering them in the list highlights the group).
    public let groupOfHiddenChild: [NodeID: SegmentReference]

    public subscript(reference: SegmentReference) -> RadialSegment { rings[reference.ring][reference.index] }

    public var segmentCount: Int { rings.reduce(0) { $0 + $1.count } }

    /// The segment in `ring` covering `angle` (1/16 degree, any value; it is wrapped).
    public func segment(ring: Int, angle: Double) -> SegmentReference? {
        guard rings.indices.contains(ring) else { return nil }
        var angle = angle.truncatingRemainder(dividingBy: RadialLayout.fullCircle)
        if angle < 0 { angle += RadialLayout.fullCircle }
        let segments = rings[ring]
        // Last segment whose start <= angle.
        var low = 0
        var high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].start <= angle { low = mid + 1 } else { high = mid }
        }
        let index = low - 1
        guard index >= 0, segments[index].contains(angle: angle) else { return nil }
        return SegmentReference(ring: ring, index: index)
    }

    /// The segment that draws `node`: its own, or the files group it was folded into.
    public func reference(for node: NodeID) -> SegmentReference? {
        if let group = groupOfHiddenChild[node] { return group }
        for (ring, segments) in rings.enumerated() {
            if let index = segments.firstIndex(where: { $0.node == node }) {
                return SegmentReference(ring: ring, index: index)
            }
        }
        return nil
    }
}
