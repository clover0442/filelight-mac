// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import CoreGraphics
import FilelightCore
import Foundation
import Testing
@testable import Filelight

/// A folder of real files for a test, removed afterwards.
final class Fixture {
    let root: URL

    init() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        root = base.appendingPathComponent("FilelightAppTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try file("alpha/one.bin", size: 300_000)
        try file("alpha/two.bin", size: 100_000)
        try file("beta/three.bin", size: 50_000)
        try file("gamma.bin", size: 80_000)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func file(_ relative: String, size: Int) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Random bytes, so APFS can't store the file compressed or sparse.
        var bytes = [UInt8](repeating: 0, count: size)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0 ... 255) }
        try Data(bytes).write(to: url)
    }

    var path: String { FileTree.normalise(root.path(percentEncoded: false)) }
}

@MainActor
struct AppModelTests {
    let fixture: Fixture
    let model: AppModel

    init() throws {
        fixture = try Fixture()
        let defaults = UserDefaults(suiteName: "FilelightAppTests-\(UUID().uuidString)")!
        model = AppModel(preferences: Preferences(defaults: defaults), coordinator: ScanCoordinator())
    }

    private func waitUntilReady(_ timeout: Duration = .seconds(20)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while model.phase != .ready, clock.now < deadline {
            if case .failed = model.phase { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(model.phase == .ready, "phase is \(model.phase)")
    }

    @Test func scansAndNavigates() async throws {
        model.open(path: fixture.path)
        try await waitUntilReady()
        let tree = try #require(model.tree)
        #expect(model.currentPath == fixture.path)
        #expect(tree.descendantCount(tree.root) == 6)
        #expect(tree.size(tree.root) >= 530_000)

        let alpha = try #require(tree.node(atPath: fixture.path + "/alpha"))
        model.zoom(into: alpha)
        #expect(model.currentPath == fixture.path + "/alpha")
        #expect(model.phase == .ready) // inside the scan: no rescan
        #expect(model.canGoBack)

        model.goBack()
        #expect(model.currentPath == fixture.path)
        model.goForward()
        #expect(model.currentPath == fixture.path + "/alpha")
        model.goUp()
        #expect(model.currentPath == fixture.path)
        #expect(model.history.back == [fixture.path, fixture.path + "/alpha"])
    }

    @Test func goingAboveTheScanRescansTheParent() async throws {
        model.open(path: fixture.path + "/alpha")
        try await waitUntilReady()
        model.goUp()
        try await waitUntilReady()
        #expect(model.currentPath == fixture.path)
        #expect(model.tree?.rootPath == fixture.path)
    }

    @Test func layoutDrawsTheLargestItemsFirst() async throws {
        model.open(path: fixture.path)
        try await waitUntilReady()
        let tree = try #require(model.tree)
        let result = try #require(model.layout(side: 600, colors: ColorSettings()))
        let names = result.map.rings[0].compactMap(\.node).map { tree.name($0) }
        #expect(names.first == "alpha")
        #expect(result.colors.map(\.count) == result.map.rings.map(\.count))
    }

    @Test func missingFolderFails() {
        model.open(path: fixture.path + "/does-not-exist")
        #expect(model.phase == .failed(AppModel.LoadFailure(path: fixture.path + "/does-not-exist", reason: .notFound)))
    }

    @Test func fileIsNotAFolder() {
        model.open(path: fixture.path + "/gamma.bin")
        guard case let .failed(failure) = model.phase else {
            Issue.record("expected a failure"); return
        }
        #expect(failure.reason == .notAFolder)
    }

    @Test func trashUpdatesTheMapAndUndoPutsItBack() async throws {
        model.open(path: fixture.path)
        try await waitUntilReady()
        let tree = try #require(model.tree)
        let gamma = try #require(tree.node(atPath: fixture.path + "/gamma.bin"))
        let sizeBefore = tree.size(tree.root)
        let gammaSize = tree.size(gamma)

        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        model.moveToTrash([gamma], undoManager: undo)
        undo.endUndoGrouping()

        #expect(!FileManager.default.fileExists(atPath: fixture.path + "/gamma.bin"))
        let after = try #require(model.tree)
        #expect(after.size(after.root) == sizeBefore - gammaSize)
        #expect(after.node(atPath: fixture.path + "/gamma.bin") == nil)

        undo.undo()
        #expect(FileManager.default.fileExists(atPath: fixture.path + "/gamma.bin"))
        try await waitUntilReady()
        let restored = try #require(model.tree)
        #expect(restored.node(atPath: fixture.path + "/gamma.bin") != nil)
        #expect(restored.size(restored.root) == sizeBefore)
    }

    @Test func multipleSelectionKeepsFocusAndShrinksWhenItemsGo() async throws {
        model.open(path: fixture.path)
        try await waitUntilReady()
        let tree = try #require(model.tree)
        let alpha = try #require(tree.node(atPath: fixture.path + "/alpha"))
        let beta = try #require(tree.node(atPath: fixture.path + "/beta"))
        let gamma = try #require(tree.node(atPath: fixture.path + "/gamma.bin"))

        model.selection = beta
        model.select([alpha, beta, gamma])
        #expect(model.selection == beta, "the focus stays on an item that is still selected")
        #expect(model.selectedNodes == [alpha, beta, gamma])
        #expect(model.orderedSelection == [alpha, gamma, beta], "tree order: largest first")

        model.select([alpha, gamma])
        #expect(model.selection == alpha)

        model.requestPermanentDeletion(model.orderedSelection)
        model.confirmPermanentDeletion()
        #expect(model.selectedNodes.isEmpty)
        #expect(model.selection == nil)

        // Choosing one item, as the map does, replaces a multiple selection.
        let after = try #require(model.tree)
        let remainingBeta = try #require(after.node(atPath: fixture.path + "/beta"))
        model.select([remainingBeta, after.root])
        model.selection = remainingBeta
        #expect(model.selectedNodes == [remainingBeta])
    }

    /// The Core Graphics renderer draws each segment in its fill colour, with no GPU or window.
    @Test func rendererFillsSegmentsWithTheirColours() async throws {
        model.open(path: fixture.path)
        try await waitUntilReady()
        let side = 400
        let layout = try #require(model.layout(side: Double(side), colors: ColorSettings()))
        let geometry = MapGeometry(rect: CGRect(x: 0, y: 0, width: side, height: side),
                                   ringCount: layout.map.rings.count)
        let renderer = MapRenderer(map: layout.map, colors: layout.colors, geometry: geometry,
                                   highlighted: nil, selected: [], differentiateWithoutColor: false, isDark: false)

        let context = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // The renderer expects a flipped context, as AppKit gives a flipped view.
        context.translateBy(x: 0, y: CGFloat(side))
        context.scaleBy(x: 1, y: -1)
        renderer.draw(in: context)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)

        let first = try #require(layout.map.rings.first?.first)
        let expected = try #require(MapRenderer.color(layout.colors[0][0].fill).converted(
            to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components)
        let point = geometry.midpoint(of: first)
        // Memory rows run top to bottom, like the flipped coordinates.
        let offset = (Int(point.y) * side + Int(point.x)) * 4
        for channel in 0 ..< 3 {
            let drawn = Double(pixels[offset + channel]) / 255
            #expect(abs(drawn - Double(expected[channel])) < 0.02, "channel \(channel) of the first segment")
        }
        #expect(pixels[offset + 3] == 255, "the segment is opaque")
        #expect(pixels[3] == 0, "the corner outside the rings stays clear")
    }

    @Test func titleNamesTheFolderNotItsPath() async throws {
        model.open(path: fixture.path)
        try await waitUntilReady()
        #expect(model.windowTitle == (fixture.path as NSString).lastPathComponent)
        let tree = try #require(model.tree)
        #expect(tree.displayName(tree.root) == (fixture.path as NSString).lastPathComponent)
        let alpha = try #require(tree.node(atPath: fixture.path + "/alpha"))
        model.zoom(into: alpha)
        #expect(model.windowTitle == "alpha")
    }

    @Test func deletionNeedsConfirmation() async throws {
        model.open(path: fixture.path)
        try await waitUntilReady()
        let tree = try #require(model.tree)
        let beta = try #require(tree.node(atPath: fixture.path + "/beta"))
        model.requestPermanentDeletion([beta])
        #expect(model.pendingPermanentDeletion == [fixture.path + "/beta"])
        #expect(FileManager.default.fileExists(atPath: fixture.path + "/beta"))
        model.confirmPermanentDeletion()
        #expect(!FileManager.default.fileExists(atPath: fixture.path + "/beta"))
        #expect(model.tree?.node(atPath: fixture.path + "/beta") == nil)
    }

    @Test func otherWindowsDropDeletedItems() async throws {
        let coordinator = ScanCoordinator()
        let defaults = UserDefaults(suiteName: "FilelightAppTests-\(UUID().uuidString)")!
        let first = AppModel(preferences: Preferences(defaults: defaults), coordinator: coordinator)
        let second = AppModel(preferences: Preferences(defaults: defaults), coordinator: coordinator)
        first.open(path: fixture.path)
        second.open(path: fixture.path + "/alpha")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(20)
        while (first.phase != .ready || second.phase != .ready), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let tree = try #require(first.tree)
        let one = try #require(tree.node(atPath: fixture.path + "/alpha/one.bin"))
        first.requestPermanentDeletion([one])
        first.confirmPermanentDeletion()
        #expect(second.tree?.node(atPath: fixture.path + "/alpha/one.bin") == nil)
    }

    @Test func defaultWindowFitsTheScreen() {
        // The 1024 by 768 display of the macOS 26 CI runner, below the menu bar and above the Dock.
        let small = CGRect(x: 0, y: 70, width: 1024, height: 668)
        #expect(FilelightApp.defaultWindowSize(visibleFrame: small) == CGSize(width: 984, height: 628))
        let large = CGRect(x: 0, y: 0, width: 1728, height: 1079)
        #expect(FilelightApp.defaultWindowSize(visibleFrame: large) == CGSize(width: 1120, height: 740))
        #expect(FilelightApp.defaultWindowSize(visibleFrame: nil) == CGSize(width: 1120, height: 740))
        let tiny = CGRect(x: 0, y: 0, width: 800, height: 300)
        #expect(FilelightApp.defaultWindowSize(visibleFrame: tiny) == CGSize(width: 860, height: 360))
    }

    @Test func detailColumnDoesNotCountTheSidebarTwice() {
        #expect(DetailView.minimumWidth(sidebarOverlap: 0) == 420)
        if #available(macOS 26, *) {
            #expect(DetailView.minimumWidth(sidebarOverlap: 238) == 182)
            #expect(DetailView.minimumWidth(sidebarOverlap: 500) == 0)
        } else {
            #expect(DetailView.minimumWidth(sidebarOverlap: 238) == 420)
        }
    }

    @Test func windowFitterKeepsTheWindowOnScreen() {
        typealias Fitter = WindowFitter.FitterView
        let visible = CGRect(x: 0, y: 70, width: 1024, height: 668)
        // Wider than the screen and below the Dock: shrunk and moved up.
        #expect(Fitter.fitted(CGRect(x: 0, y: 25, width: 1227, height: 633), in: visible,
                              minimum: CGSize(width: 860, height: 400))
                == CGRect(x: 0, y: 70, width: 1024, height: 633))
        // Off the right edge only: moved back, not shrunk.
        #expect(Fitter.fitted(CGRect(x: 400, y: 100, width: 800, height: 500), in: visible, minimum: .zero)
                == CGRect(x: 224, y: 100, width: 800, height: 500))
        // Already on screen: left alone.
        #expect(Fitter.fitted(CGRect(x: 100, y: 100, width: 800, height: 500), in: visible, minimum: .zero) == nil)
        // The window's minimum size can't fit: left alone rather than fighting its layout.
        #expect(Fitter.fitted(CGRect(x: 0, y: 70, width: 1227, height: 633), in: visible,
                              minimum: CGSize(width: 1100, height: 400)) == nil)
    }
}
