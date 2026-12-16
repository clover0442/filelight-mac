// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import XCTest

final class LaunchTests: XCTestCase {
    private var fixture: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        fixture = base.appendingPathComponent("FilelightUITests-\(UUID().uuidString)", isDirectory: true)
        try write("Alpha/one.bin", size: 300_000)
        try write("Alpha/two.bin", size: 100_000)
        try write("Beta/three.bin", size: 50_000)
        try write("gamma.bin", size: 80_000)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: fixture)
    }

    private func write(_ relative: String, size: Int) throws {
        let url = fixture.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0 ..< size).map { _ in UInt8.random(in: 0 ... 255) }).write(to: url)
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        // Skip the Full Disk Access introduction and scan the fixture straight away.
        app.launchArguments = ["-didShowFullDiskAccessIntro", "YES", "--scan", fixture.path]
        app.launch()
        return app
    }

    @MainActor
    func testLaunchWithoutAFolderShowsTheEmptyState() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-didShowFullDiskAccessIntro", "YES"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Scan Home Folder"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testMapHoverZoomAndContextMenu() throws {
        let app = launch()
        let map = app.descendants(matching: .any)["RadialMap"]
        XCTAssertTrue(map.waitForExistence(timeout: 30), "the map should appear after scanning")
        let centre = app.descendants(matching: .any)["CentreDisc"]
        XCTAssertTrue(centre.exists)

        // Alpha is the largest folder, so its segment starts at 3 o'clock and covers 12 o'clock.
        // Aim just outside the centre disc, straight up.
        let disc = centre.frame
        let pointAboveDisc = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: disc.midX - app.windows.firstMatch.frame.minX,
                                 dy: disc.minY - app.windows.firstMatch.frame.minY - disc.height * 0.4))
        pointAboveDisc.hover()
        let card = app.descendants(matching: .any)["HoverCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "hovering a segment shows its details")

        pointAboveDisc.rightClick()
        XCTAssertTrue(app.menuItems["Move to Trash"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.menuItems["Show in Finder"].exists)
        app.typeKey(.escape, modifierFlags: [])

        pointAboveDisc.click()
        let zoomed = NSPredicate(format: "value CONTAINS %@", "Alpha")
        expectation(for: zoomed, evaluatedWith: centre)
        waitForExpectations(timeout: 5)

        centre.click()
        let back = NSPredicate(format: "value CONTAINS %@", fixture.lastPathComponent)
        expectation(for: back, evaluatedWith: centre)
        waitForExpectations(timeout: 5)
    }
}
