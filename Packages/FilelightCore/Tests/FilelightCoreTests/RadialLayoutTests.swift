// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import Foundation
import Testing
@testable import FilelightCore

/// Golden tests: the Swift layout and colours against the upstream algorithm, as recorded by
/// Tools/reference-layout (regenerate with Tools/reference-layout/generate_fixtures.py).
@Suite("Radial layout")
struct RadialLayoutTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/layout")
    static let rootPath = "/golden"

    struct GoldenCase: CustomStringConvertible, Sendable {
        let tree: String
        let index: Int
        let arguments: [String]
        var description: String { "\(tree).\(index) [\(arguments.joined(separator: " "))]" }

        var parameters: RadialLayout.Parameters {
            RadialLayout.Parameters(requestedDepth: Int(arguments[0])!, mapHeight: Double(arguments[1])!,
                                    margin: Double(arguments[2])!, showSmallFiles: arguments[3] != "0",
                                    angles: .legacy)
        }

        var colorSettings: ColorSettings {
            let scheme: ColorScheme = switch arguments[4] {
            case "high": .highContrast
            case "accent": .accent
            default: .rainbow
            }
            var settings = ColorSettings(scheme: scheme, contrast: Int(arguments[5])!)
            if arguments.count >= 12 {
                let c = arguments[6...].map { Int($0)! }
                settings.accentEnd = RGB(red: c[0], green: c[1], blue: c[2])
                settings.accentStart = RGB(red: c[3], green: c[4], blue: c[5])
            }
            return settings
        }
    }

    static let cases: [GoldenCase] = {
        let text = (try? String(contentsOf: fixtures.appendingPathComponent("cases.tsv"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            return GoldenCase(tree: String(fields[0]), index: Int(fields[1])!,
                              arguments: fields[2].split(separator: " ").map(String.init))
        }
    }()

    /// Parses the harness input format: `D name`, `F size name`, `U`.
    static func loadTree(_ name: String) throws -> FileTree {
        let text = try String(contentsOf: fixtures.appendingPathComponent(name + ".tree"), encoding: .utf8)
        var stack: [(name: String, entries: [TreeEntry])] = [("", [])]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            switch line.first {
            case "D":
                stack.append((String(line.dropFirst(2)), []))
            case "F":
                let rest = line.dropFirst(2)
                let space = rest.firstIndex(of: " ")!
                let size = UInt64(rest[..<space])!
                stack[stack.count - 1].entries.append(.file(String(rest[rest.index(after: space)...]), size: size))
            case "U":
                let folder = stack.removeLast()
                stack[stack.count - 1].entries.append(.folder(folder.name, folder.entries))
            default:
                Issue.record("unexpected line \(line)")
            }
        }
        return FileTree(rootPath: rootPath, entries: stack[0].entries)
    }

    static func relativePath(_ tree: FileTree, _ id: NodeID) -> String {
        if id == tree.root { return "" }
        return String(tree.path(id).dropFirst(rootPath.count + 1))
    }

    /// Formats a map exactly like the harness does.
    static func render(_ map: RadialMap, _ colors: [[SegmentColor]], _ tree: FileTree) -> String {
        var out = "visible \(map.visibleDepth) breadth \(map.ringBreadth)\n"
        for (ring, segments) in map.rings.enumerated() {
            for (index, segment) in segments.enumerated() {
                out += "\(ring) \(Int(segment.start)) \(Int(segment.length)) "
                switch segment.content {
                case let .filesGroup(parent, count):
                    out += "G \(segment.size) 0 [\(relativePath(tree, parent))] \(count) "
                case let .node(id):
                    out += "\(segment.isFolder ? "D" : "F") \(segment.size) \(segment.hasHiddenChildren ? 1 : 0) \(relativePath(tree, id)) "
                }
                let color = colors[ring][index]
                out += "\(color.fill) \(color.outline)\n"
            }
        }
        return out
    }

    @Test("fixtures are present")
    func fixturesPresent() {
        #expect(Self.cases.count >= 100)
    }

    @Test("legacy angles match upstream exactly", arguments: cases)
    func matchesUpstream(_ golden: GoldenCase) throws {
        let tree = try Self.loadTree(golden.tree)
        let map = RadialLayout.make(tree: tree, root: tree.root, parameters: golden.parameters)
        let colors = SegmentColors.colors(for: map, tree: tree, settings: golden.colorSettings)
        let expected = try String(contentsOf: Self.fixtures.appendingPathComponent("\(golden.tree).\(golden.index).expected"),
                                  encoding: .utf8)
        let actual = Self.render(map, colors, tree)
        if actual != expected {
            let a = actual.split(separator: "\n"), e = expected.split(separator: "\n")
            let first = (0 ..< min(a.count, e.count)).first { a[$0] != e[$0] } ?? min(a.count, e.count)
            Issue.record("""
                first difference at line \(first + 1) (\(a.count) lines vs \(e.count) expected)
                  got:      \(first < a.count ? String(a[first]) : "<end>")
                  expected: \(first < e.count ? String(e[first]) : "<end>")
                """)
        }
    }

    @Test("precise angles keep upstream's structure and close the circle", arguments: cases)
    func preciseMode(_ golden: GoldenCase) throws {
        let tree = try Self.loadTree(golden.tree)
        var parameters = golden.parameters
        let legacy = RadialLayout.make(tree: tree, root: tree.root, parameters: parameters)
        parameters.angles = .precise
        let precise = RadialLayout.make(tree: tree, root: tree.root, parameters: parameters)

        #expect(precise.visibleDepth == legacy.visibleDepth)
        #expect(precise.ringBreadth == legacy.ringBreadth)
        #expect(precise.rings.map { $0.map(\.content) } == legacy.rings.map { $0.map(\.content) })
        for (ring, segments) in precise.rings.enumerated() {
            for (index, segment) in segments.enumerated() {
                let old = legacy.rings[ring][index]
                // A start is a sum of lengths of earlier segments (siblings and ancestors' siblings); truncation
                // loses under one unit (1/16 degree) on each, so the drift is below the number of segments.
                #expect(abs(segment.start - old.start) < Double(legacy.segmentCount))
                if !segment.isFilesGroup {
                    #expect(segment.length >= old.length && segment.length < old.length + 1)
                }
            }
        }
        // Ring 0 always spans the full circle in precise mode when something is drawn.
        if let last = precise.rings[0].last, precise.rings[0].contains(where: \.isFilesGroup) {
            #expect(abs(last.end - RadialLayout.fullCircle) < 1e-6)
        }
    }
}

/// Ports of upstream autotests/mapUpdateTest.cpp.
@Suite("Map update (upstream)")
struct MapUpdateTests {
    @Test("an empty root produces no segments")
    func emptyRoot() {
        let tree = FileTree(rootPath: "/r", entries: [])
        let map = RadialLayout.make(tree: tree, root: tree.root)
        #expect(map.segmentCount == 0)
    }

    @Test("an empty child folder produces no segments")
    func emptyChild() {
        let tree = FileTree(rootPath: "/r", entries: [.folder("empty", [])])
        let map = RadialLayout.make(tree: tree, root: tree.root)
        #expect(map.segmentCount == 0)
    }

    @Test("small files are grouped into one segment")
    func groupedFiles() throws {
        let tree = FileTree(rootPath: "/r", entries: [
            .file("large", size: 10000), .file("small-a", size: 30), .file("small-b", size: 30),
        ])
        let map = RadialLayout.make(tree: tree, root: tree.root)
        #expect(map.segmentCount == 2)
        let group = try #require(map.rings[0].last)
        #expect(group.content == .filesGroup(parent: tree.root, itemCount: 2))
        #expect(group.size == 60)
        let small = try #require(tree.node(atPath: "/r/small-a"))
        #expect(map.groupOfHiddenChild[small] == SegmentReference(ring: 0, index: 1))
    }
}

@Suite("Hit testing")
struct HitTestTests {
    static let tree = FileTree(rootPath: "/r", entries: [
        .folder("a", [.file("a1", size: 3000), .file("a2", size: 1000)]),
        .file("b", size: 2000),
        .folder("c", [.file("c1", size: 2000)]),
    ])

    @Test("every angle on a fully covered ring finds the segment containing it")
    func everyAngle() throws {
        let tree = Self.tree
        let map = RadialLayout.make(tree: tree, root: tree.root)
        for ring in map.rings.indices {
            for angle in stride(from: 0.0, to: RadialLayout.fullCircle, by: 7.3) {
                let linear = map.rings[ring].firstIndex { $0.contains(angle: angle) }
                #expect(map.segment(ring: ring, angle: angle)?.index == linear)
            }
        }
    }

    @Test("rings out of range find nothing; angles wrap around the circle")
    func outOfRange() {
        let tree = Self.tree
        var parameters = RadialLayout.Parameters()
        parameters.angles = .precise
        let map = RadialLayout.make(tree: tree, root: tree.root, parameters: parameters)
        #expect(map.segment(ring: -1, angle: 0) == nil)
        #expect(map.segment(ring: map.rings.count, angle: 0) == nil)
        let last = SegmentReference(ring: 0, index: map.rings[0].count - 1)
        #expect(map.segment(ring: 0, angle: -1) == last)
        #expect(map.segment(ring: 0, angle: RadialLayout.fullCircle) == SegmentReference(ring: 0, index: 0))
        #expect(map.segment(ring: 0, angle: 3 * RadialLayout.fullCircle - 0.5) == last)
    }

    @Test("nodes map back to their segments")
    func reverseLookup() throws {
        let tree = Self.tree
        let map = RadialLayout.make(tree: tree, root: tree.root)
        let a1 = try #require(tree.node(atPath: "/r/a/a1"))
        let reference = try #require(map.reference(for: a1))
        #expect(map[reference].node == a1)
        #expect(reference.ring == 1)
    }

    @Test("view size changes the map height like upstream's resize")
    func mapHeight() {
        #expect(RadialLayout.mapHeight(forViewSide: 100) == 240)
        #expect(RadialLayout.mapHeight(forViewSide: 800) == 760)
        #expect(RadialLayout.upstreamMapHeight == 240)
    }
}

@Suite("Colours")
struct ColorTests {
    @Test("Qt 6 RGB to HSV conversion", arguments: [
        (RGB(red: 0, green: 122, blue: 255), HSV(hue: 211, saturation: 255, value: 255)),
        (RGB(red: 236, green: 236, blue: 236), HSV(hue: -1, saturation: 0, value: 236)),
        (RGB(red: 255, green: 0, blue: 0), HSV(hue: 0, saturation: 255, value: 255)),
        (RGB(red: 0, green: 0, blue: 0), HSV(hue: -1, saturation: 0, value: 0)),
        (RGB(red: 10, green: 200, blue: 30), HSV(hue: 126, saturation: 242, value: 200)),
    ])
    func qtConversion(_ rgb: RGB, _ hsv: HSV) {
        #expect(rgb.qtHSV == hsv)
    }

    @Test("the dark mode value scale only darkens rainbow colours")
    func darkMode() {
        let tree = FileTree(rootPath: "/r", entries: [.folder("a", [.file("x", size: 100)]), .file("b", size: 50)])
        let map = RadialLayout.make(tree: tree, root: tree.root)
        let light = SegmentColors.colors(for: map, tree: tree, settings: ColorSettings())
        let settings = ColorSettings.standard(dark: true)
        let dark = SegmentColors.colors(for: map, tree: tree, settings: settings)
        for (l, d) in zip(light.joined(), dark.joined()) {
            #expect(d.fill.hue == l.fill.hue)
            #expect(d.fill.value < l.fill.value)
        }
        #expect(ColorSettings.standard(dark: false) == ColorSettings(), "light mode keeps upstream's colours")
    }

    @Test("files are darkened more than folders in dark mode")
    func darkModeFiles() throws {
        let tree = FileTree(rootPath: "/r", entries: [.folder("a", [.file("x", size: 100)]), .file("b", size: 90)])
        let map = RadialLayout.make(tree: tree, root: tree.root)
        let light = SegmentColors.colors(for: map, tree: tree, settings: ColorSettings())
        let dark = SegmentColors.colors(for: map, tree: tree, settings: .standard(dark: true))
        let ring = try #require(map.rings.first)
        let folder = try #require(ring.firstIndex { $0.isFolder })
        let file = try #require(ring.firstIndex { !$0.isFolder && !$0.isFilesGroup })
        let folderRatio = Double(dark[0][folder].fill.value) / Double(light[0][folder].fill.value)
        let fileRatio = Double(dark[0][file].fill.value) / Double(light[0][file].fill.value)
        #expect(fileRatio < folderRatio)
        #expect(abs(fileRatio - ColorSettings.darkModeRainbowValueScale * ColorSettings.darkModeRainbowFileValueScale) < 0.02)
    }
}
