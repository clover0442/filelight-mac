// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import AppKit
import XCTest

/// Takes screenshots of the main states, in light and dark appearance, for reviewing the design
/// on each macOS version CI runs. They are kept as test attachments (the sandboxed test runner
/// can't write elsewhere); CI exports them from the result bundle. Only runs when `SCREENSHOTS`
/// is 1 (CI passes `TEST_RUNNER_SCREENSHOTS`). It checks nothing beyond the map appearing, so a
/// missed hover target costs a screenshot, not the build.
final class ScreenshotTests: XCTestCase {
    private var fixture: URL!

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["SCREENSHOTS"] == "1" else {
            throw XCTSkip("Set SCREENSHOTS=1 to take screenshots")
        }
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        fixture = base.appendingPathComponent("Example Folder", isDirectory: true)
        try? FileManager.default.removeItem(at: fixture)
        try makeFixture()
    }

    override func tearDownWithError() throws {
        if let fixture { try? FileManager.default.removeItem(at: fixture) }
    }

    /// Something shaped like a home folder: a few large folders, nesting, and many small files.
    private func makeFixture() throws {
        let megabyte = 1_000_000
        let layout: [(String, Int)] = [
            ("Movies/Holiday 2025.mov", 9 * megabyte), ("Movies/Talks/keynote.mp4", 4 * megabyte),
            ("Movies/Talks/workshop.mp4", 2 * megabyte),
            ("Music/Albums/First/01.m4a", 900_000), ("Music/Albums/First/02.m4a", 800_000),
            ("Music/Albums/Second/01.m4a", 1_200_000), ("Music/Albums/Second/02.m4a", 700_000),
            ("Music/Podcasts/episode.mp3", 1_500_000),
            ("Pictures/2024/beach.heic", 1_800_000), ("Pictures/2024/city.heic", 1_400_000),
            ("Pictures/2025/garden.heic", 2_200_000), ("Pictures/2025/snow.heic", 1_100_000),
            ("Pictures/Screenshots/one.png", 400_000), ("Pictures/Screenshots/two.png", 300_000),
            ("Developer/app/build/output.o", 2_600_000), ("Developer/app/Sources/main.swift", 40_000),
            ("Developer/library/archive.tar", 1_900_000), ("Developer/library/README.md", 8_000),
            ("Downloads/installer.dmg", 3_200_000), ("Downloads/manual.pdf", 600_000),
            ("Documents/report.pages", 700_000), ("Documents/budget.numbers", 300_000),
        ]
        for (path, size) in layout { try write(path, size: size) }
        for index in 0 ..< 40 { try write("Documents/Notes/note \(index).txt", size: 4_000 + index * 600) }
        try write("archive.zip", size: 2_400_000)
    }

    private func write(_ relative: String, size: Int) throws {
        let url = fixture.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A repeated byte is quick to write; APFS stores it in full (it neither compresses nor
        // makes it sparse unless asked).
        try Data(repeating: 0xA5, count: size).write(to: url)
    }

    /// Reports the window's and columns' frames next to the screen's, as a GitHub notice (the
    /// line passes through xcodebuild's output), to check that the window fits each runner's
    /// display. XCUITest frames have a top-left origin; NSScreen's have a bottom-left one.
    @MainActor
    private func reportGeometry(_ app: XCUIApplication, _ stage: String) {
        func frame(_ identifier: String) -> String {
            let element = app.descendants(matching: .any)[identifier]
            return element.exists ? "\(element.frame)" : "none"
        }
        let screen = NSScreen.main.map { "\($0.frame), visible \($0.visibleFrame)" } ?? "unknown"
        print("::notice title=Geometry \(stage)::window \(app.windows.firstMatch.frame); screen \(screen); "
              + "map \(frame("RadialMap")); contents \(frame("ContentsList"))")
    }

    @MainActor
    private func save(_ screenshot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func launch(dark: Bool, scanning: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = ["-didShowFullDiskAccessIntro", "YES", "--appearance", dark ? "dark" : "light"]
        if scanning { arguments += ["--scan", fixture.path] }
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @MainActor
    func testScreenshots() throws {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"

            let empty = launch(dark: dark, scanning: false)
            if empty.buttons["Scan Home Folder"].waitForExistence(timeout: 15) {
                reportGeometry(empty, "\(mode) empty")
                save(empty.windows.firstMatch.screenshot(), "\(mode)-1-empty")
            }
            empty.terminate()

            let app = launch(dark: dark, scanning: true)
            let window = app.windows.firstMatch
            let map = app.descendants(matching: .any)["RadialMap"]
            XCTAssertTrue(map.waitForExistence(timeout: 30), "the map should appear after scanning")
            sleep(1)
            reportGeometry(app, "\(mode) map")
            save(window.screenshot(), "\(mode)-2-map")

            // Hover the largest folder, just above the centre disc.
            let centre = app.descendants(matching: .any)["CentreDisc"]
            if centre.exists {
                let disc = centre.frame
                let point = window.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: disc.midX - window.frame.minX,
                                         dy: disc.minY - window.frame.minY - disc.height * 0.4))
                point.hover()
                _ = app.descendants(matching: .any)["HoverCard"].waitForExistence(timeout: 5)
                save(window.screenshot(), "\(mode)-3-hover")

                point.rightClick()
                if app.menuItems["Move to Trash"].waitForExistence(timeout: 5) {
                    save(XCUIScreen.main.screenshot(), "\(mode)-4-context-menu")
                }
                app.typeKey(.escape, modifierFlags: [])
            }

            // Several items selected in the inspector list: the three largest folders, by name.
            // Rows are found by label and clicked only if hittable, so a layout difference costs
            // this screenshot rather than the run.
            let list = app.descendants(matching: .any)["ContentsList"]
            func row(_ name: String) -> XCUIElement? {
                let match = list.descendants(matching: .any)
                    .matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
                return match.exists && match.isHittable ? match : nil
            }
            if let first = row("Movies"), let third = row("Music") {
                first.click()
                XCUIElement.perform(withKeyModifiers: .shift) { third.click() }
                sleep(1)
                save(window.screenshot(), "\(mode)-5-multiple-selection")
            }

            app.typeKey(",", modifierFlags: .command)
            sleep(2)
            save(XCUIScreen.main.screenshot(), "\(mode)-6-settings")
            app.terminate()
        }
    }
}
