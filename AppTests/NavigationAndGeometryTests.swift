// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import CoreGraphics
import FilelightCore
import Testing
@testable import Filelight

struct NavigationHistoryTests {
    @Test func backAndForward() {
        var history = NavigationHistory()
        history.visit("/a")
        history.visit("/a/b")
        history.visit("/a/b/c")
        #expect(history.goBack() == "/a/b")
        #expect(history.goBack() == "/a")
        #expect(history.goBack() == nil)
        #expect(history.goForward() == "/a/b")
        #expect(history.current == "/a/b")
        history.visit("/x")
        #expect(!history.canGoForward)
        #expect(history.back == ["/a", "/a/b"])
    }

    @Test func revisitingTheSamePathAddsNothing() {
        var history = NavigationHistory()
        history.visit("/a")
        history.visit("/a")
        #expect(!history.canGoBack)
    }

    @Test func replacingKeepsHistory() {
        var history = NavigationHistory()
        history.visit("/a")
        history.visit("/a/b")
        history.replaceCurrent(with: "/a/c")
        #expect(history.current == "/a/c")
        #expect(history.back == ["/a"])
    }
}

struct MapGeometryTests {
    let geometry = MapGeometry(rect: CGRect(x: 0, y: 0, width: 600, height: 400), ringCount: 3)

    @Test func ringsFillTheShorterSide() {
        #expect(geometry.centre == CGPoint(x: 300, y: 200))
        #expect(geometry.unit == 50) // 400 / 2 / (3 + 1)
        #expect(geometry.outerRadius == 200)
    }

    @Test func anglesRunCounterclockwiseFromThreeOClock() {
        #expect(MapGeometry.angle(dx: 10, dy: 0) == 0)
        #expect(abs(MapGeometry.angle(dx: 0, dy: -10) - 90 * 16) < 1e-9) // up on screen
        #expect(abs(MapGeometry.angle(dx: -10, dy: 0) - 180 * 16) < 1e-9)
        #expect(abs(MapGeometry.angle(dx: 0, dy: 10) - 270 * 16) < 1e-9)
    }

    @Test func hitTesting() {
        #expect(geometry.hit(CGPoint(x: 300, y: 200)) == .centre)
        #expect(geometry.hit(CGPoint(x: 375, y: 200)) == .ring(0, angle: 0))
        guard case let .ring(ring, angle) = geometry.hit(CGPoint(x: 300, y: 25)) else {
            Issue.record("expected a ring"); return
        }
        #expect(ring == 2)
        #expect(abs(angle - 90 * 16) < 1e-9)
        #expect(geometry.hit(CGPoint(x: 300, y: 199 + 200)) == .ring(2, angle: 270 * 16))
        #expect(geometry.hit(CGPoint(x: 300, y: 405)) == .outside)
        #expect(geometry.hit(CGPoint(x: 0, y: 0)) == .outside)
    }

    @Test func pointsRoundTrip() {
        for angle in stride(from: 0.0, to: 5760, by: 360) {
            let point = geometry.point(radius: 120, angle: angle)
            guard case let .ring(ring, found) = geometry.hit(point) else {
                Issue.record("missed at \(angle)"); continue
            }
            #expect(ring == 1)
            #expect(abs(found - angle) < 1e-6 || abs(found - angle) > 5759)
        }
    }

    @Test func segmentPathsContainTheirMidpoints() {
        let tree = FileTree(rootPath: "/r", entries: [
            .folder("a", [.file("x", size: 600)]), .file("b", size: 300), .file("c", size: 100),
        ])
        let map = RadialLayout.make(tree: tree, root: tree.root)
        let geometry = MapGeometry(rect: CGRect(x: 0, y: 0, width: 500, height: 500), ringCount: map.rings.count)
        for segment in map.rings.joined() {
            #expect(geometry.path(for: segment).contains(geometry.midpoint(of: segment)))
        }
    }
}
