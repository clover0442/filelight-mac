// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import CoreGraphics
import FilelightCore
import SwiftUI

/// Where the rings sit in a view. As in upstream's QML map, the centre disc has radius `unit`
/// and ring `i` spans `unit * (i + 1)` to `unit * (i + 2)`. Angles are in 1/16 degree
/// (upstream's unit), counterclockwise from 3 o'clock.
struct MapGeometry: Equatable {
    let centre: CGPoint
    /// Ring breadth and centre radius, in points.
    let unit: CGFloat
    let ringCount: Int

    /// Fits `ringCount` rings in `rect`.
    init(rect: CGRect, ringCount: Int) {
        centre = CGPoint(x: rect.midX, y: rect.midY)
        self.ringCount = max(ringCount, 1)
        unit = max(min(rect.width, rect.height), 0) / 2 / CGFloat(self.ringCount + 1)
    }

    var centreRadius: CGFloat { unit }
    var outerRadius: CGFloat { unit * CGFloat(ringCount + 1) }

    func innerRadius(ring: Int) -> CGFloat { unit * CGFloat(ring + 1) }
    func outerRadius(ring: Int) -> CGFloat { unit * CGFloat(ring + 2) }

    enum Hit: Equatable {
        case centre
        case ring(Int, angle: Double)
        case outside
    }

    func hit(_ point: CGPoint) -> Hit {
        let dx = point.x - centre.x
        let dy = point.y - centre.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard unit > 0 else { return .outside }
        if distance < unit { return .centre }
        let ring = Int(distance / unit) - 1
        guard ring < ringCount else { return .outside }
        return .ring(ring, angle: Self.angle(dx: dx, dy: dy))
    }

    /// Screen offset to angle in 1/16 degree, in [0, 5760). Screen y grows downwards.
    static func angle(dx: CGFloat, dy: CGFloat) -> Double {
        var degrees = atan2(-Double(dy), Double(dx)) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        let angle = degrees * 16
        return angle >= RadialLayout.fullCircle ? 0 : angle
    }

    func point(radius: CGFloat, angle: Double) -> CGPoint {
        let radians = angle / 16 * .pi / 180
        return CGPoint(x: centre.x + radius * CGFloat(cos(radians)), y: centre.y - radius * CGFloat(sin(radians)))
    }

    /// The middle of a segment, for anchoring accessibility elements.
    func midpoint(of segment: RadialSegment) -> CGPoint {
        let radius = (innerRadius(ring: segment.depth) + outerRadius(ring: segment.depth)) / 2
        return point(radius: radius, angle: segment.start + segment.length / 2)
    }

    func path(for segment: RadialSegment) -> Path {
        Self.annularSector(centre: centre, inner: innerRadius(ring: segment.depth),
                           outer: outerRadius(ring: segment.depth), start: segment.start, length: segment.length)
    }

    /// A ring piece from `start` through `length` (1/16 degree, counterclockwise on screen).
    static func annularSector(centre: CGPoint, inner: CGFloat, outer: CGFloat, start: Double, length: Double) -> Path {
        var path = Path()
        // SwiftUI angles grow clockwise on screen, so negate.
        let from = Angle.degrees(-start / 16)
        let to = Angle.degrees(-(start + length) / 16)
        path.addRelativeArc(center: centre, radius: outer, startAngle: from, delta: .degrees(-length / 16))
        path.addRelativeArc(center: centre, radius: inner, startAngle: to, delta: .degrees(length / 16))
        path.closeSubpath()
        return path
    }

    /// A thin arc just outside a segment, marking a folder whose contents are not drawn.
    func hiddenContentMarker(for segment: RadialSegment) -> Path {
        var path = Path()
        let radius = outerRadius(ring: segment.depth) + max(2, unit * 0.08)
        path.addRelativeArc(center: centre, radius: radius, startAngle: .degrees(-segment.start / 16),
                            delta: .degrees(-segment.length / 16))
        return path
    }
}
