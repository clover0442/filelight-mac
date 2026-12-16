// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import FilelightCore
import Testing
@testable import Filelight

struct SmokeTests {
    @Test func coreIsLinked() {
        let tree = FileTree(rootPath: "/r", entries: [.file("a", size: 1)])
        #expect(tree.size(tree.root) == 1)
    }
}
