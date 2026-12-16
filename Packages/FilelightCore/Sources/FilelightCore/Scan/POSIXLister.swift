// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// Port of upstream src/posixWalker.cpp: opendir/readdir plus fstatat(AT_SYMLINK_NOFOLLOW).
// On macOS this is the reference the faster BulkAttributeLister is tested against.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public final class POSIXLister: DirectoryLister {
    public init() {}

    public func list(path: UnsafePointer<CChar>, _ body: (UnsafeRawBufferPointer, ListedEntry) -> Bool) -> Int32 {
        guard let dir = opendir(path) else { return errno }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        var info = stat()

        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                return errno // 0 at end of directory
            }
            let keepGoing: Bool = withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: CChar.self, capacity: 1) { name -> Bool in
                    let length = strlen(name)
                    if (length == 1 && name[0] == 0x2E) || (length == 2 && name[0] == 0x2E && name[1] == 0x2E) {
                        return true // "." and ".."
                    }
                    let nameBuffer = UnsafeRawBufferPointer(start: name, count: length)
                    guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                        // Upstream: a default (skippable) entry when stat fails.
                        return body(nameBuffer, ListedEntry(kind: .skip))
                    }
                    return body(nameBuffer, Self.entry(from: info))
                }
            }
            if !keepGoing { return 0 }
        }
    }

    static func entry(from info: stat) -> ListedEntry {
        let type = UInt32(info.st_mode) & FileMode.typeMask
        let kind: EntryKind
        switch type {
        case FileMode.directory: kind = .directory
        case FileMode.regular: kind = .file
        default: kind = .skip
        }
        #if canImport(Darwin)
        let flags = UInt32(info.st_flags)
        let dataless = flags & BSDFileFlags.dataless != 0
        let firmlink = flags & BSDFileFlags.firmlink != 0
        #else
        let dataless = false
        let firmlink = false
        #endif
        // A directory's own blocks are not counted (as upstream), and its link count only
        // reflects subdirectories, so both are reported as for the bulk lister.
        let isFile = kind == .file
        return ListedEntry(
            kind: kind,
            allocatedSize: isFile ? UInt64(max(0, Int64(info.st_blocks))) * 512 : 0,
            device: UInt64(truncatingIfNeeded: info.st_dev),
            inode: UInt64(truncatingIfNeeded: info.st_ino),
            linkCount: isFile ? UInt32(truncatingIfNeeded: info.st_nlink) : 1,
            isDataless: dataless,
            isFirmlink: firmlink
        )
    }
}
