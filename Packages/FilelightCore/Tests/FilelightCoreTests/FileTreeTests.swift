// SPDX-FileCopyrightText: 2003-2004 Max Howell <max.howell@methylblue.com>
// SPDX-FileCopyrightText: 2008-2009 Martin Sandsmark <martin.sandsmark@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Ports of upstream autotests/core/testFileTree.cpp plus arena-specific checks.

import Foundation
import Testing
@testable import FilelightCore

@Suite struct FileTreeTests {
    @Test func nodeRecordIs32Bytes() {
        #expect(MemoryLayout<Node>.size == 32)
        #expect(MemoryLayout<Node>.stride == 32)
    }

    /// Upstream TestFileTree::testDuplicate.
    @Test func duplicateKeepsSizesAndCounts() {
        let foo = FileTree(rootPath: "/foo", entries: [
            .folder("bar", [.file("onion", size: 1024)]),
            .folder("file", [.folder("light", [.file("torch", size: 128)])]),
            .file("shallot", size: 512),
        ])
        let copy = foo.subtree(foo.root)
        #expect(copy.size(copy.root) == foo.size(foo.root))
        #expect(copy.descendantCount(copy.root) == foo.descendantCount(foo.root))
        #expect(copy.dump() == foo.dump())
        #expect(foo.size(foo.root) == 1024 + 128 + 512)
        #expect(foo.descendantCount(foo.root) == 6)
    }

    @Test func subtreeRootsAtThePath() throws {
        let tree = FileTree(rootPath: "/a", entries: [
            .folder("b", [.folder("c", [.file("x", size: 10)]), .file("y", size: 5)]),
        ])
        let b = try #require(tree.node(atPath: "/a/b"))
        let sub = tree.subtree(b)
        #expect(sub.rootPath == "/a/b")
        #expect(sub.size(sub.root) == 15)
        #expect(sub.dump() == ["/ 15 3", "c 10 1 1", "c/x 10 0 0", "y 5 0 0"])
        #expect(sub.checkInvariants().isEmpty)
    }

    /// Upstream TestFileTree::testRemove, with the same expectations.
    @Test func removeUpdatesAncestors() throws {
        var root = FileTree(rootPath: "/root", entries: [
            .folder("docs", [.folder("nested", [.file("book", size: 300)]), .file("note", size: 100)]),
            .file("sibling", size: 200),
        ])
        let docs = try #require(root.node(atPath: "/root/docs"))
        let nested = try #require(root.node(atPath: "/root/docs/nested"))
        let note = try #require(root.node(atPath: "/root/docs/note"))

        let removedNested = root.remove(nested)
        #expect(removedNested)
        #expect(root.size(docs) == 100)
        #expect(root.descendantCount(docs) == 1)
        #expect(root.size(root.root) == 300)
        #expect(root.descendantCount(root.root) == 3)
        #expect(root.name(root.children(root.root).first!) == "sibling")
        #expect(root.isRemoved(nested))
        #expect(root.checkInvariants().isEmpty)

        // Removing twice is a no-op.
        let removedAgain = root.remove(nested)
        #expect(!removedAgain)
        #expect(root.size(docs) == 100)

        let removedNote = root.remove(note)
        #expect(removedNote)
        #expect(root.children(docs).isEmpty)
        #expect(root.size(docs) == 0)
        #expect(root.descendantCount(docs) == 0)
        #expect(root.size(root.root) == 200)
        #expect(root.descendantCount(root.root) == 2)
        let removedRoot = root.remove(root.root)
        #expect(!removedRoot)
        #expect(root.checkInvariants().isEmpty)
    }

    @Test func removeKeepsOtherIdentifiersStable() throws {
        var tree = FileTree(rootPath: "/r", entries: [
            .folder("a", [.file("a1", size: 50), .file("a2", size: 40)]),
            .folder("b", [.file("b1", size: 60)]),
        ])
        let a2 = try #require(tree.node(atPath: "/r/a/a2"))
        let b1 = try #require(tree.node(atPath: "/r/b/b1"))
        let a1 = try #require(tree.node(atPath: "/r/a/a1"))
        // a (90) is first; removing a1 makes it 40 < b (60), so the root re-sorts.
        tree.remove(a1)
        #expect(tree.children(tree.root).map { tree.name($0) } == ["b", "a"])
        #expect(tree.path(a2) == "/r/a/a2")
        #expect(tree.path(b1) == "/r/b/b1")
        #expect(tree.checkInvariants().isEmpty)
    }

    @Test func childrenAreSortedLargestFirstThenByName() {
        let tree = FileTree(rootPath: "/", entries: [
            .file("small", size: 1), .file("b", size: 10), .file("a", size: 10), .folder("empty", []),
        ])
        #expect(tree.children(tree.root).map { tree.name($0) } == ["a", "b", "small", "empty"])
    }

    @Test func pathsAndLookup() throws {
        let tree = FileTree(rootPath: "/Users/me/", entries: [.folder("Music", [.file("song.flac", size: 9)])])
        #expect(tree.rootPath == "/Users/me")
        let song = try #require(tree.node(atPath: "/Users/me/Music/song.flac"))
        #expect(tree.path(song) == "/Users/me/Music/song.flac")
        #expect(tree.url(song).path == "/Users/me/Music/song.flac")
        #expect(tree.depth(song) == 2)
        #expect(tree.node(atPath: "/Users/me/") == tree.root)
        #expect(tree.node(atPath: "/Users/me/Missing") == nil)
        #expect(tree.node(atPath: "/Users/meow") == nil)

        let slash = FileTree(rootPath: "/", entries: [.folder("usr", [.file("x", size: 1)])])
        #expect(slash.path(try #require(slash.node(atPath: "/usr/x"))) == "/usr/x")
        #expect(slash.isAncestor(slash.root, of: try #require(slash.node(atPath: "/usr/x"))))
    }
}
