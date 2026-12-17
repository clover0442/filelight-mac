// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// Port of upstream src/directoryEntry.h and the walker abstraction in directoryEntryListing.h.

/// What the scanner does with an entry.
public enum EntryKind: UInt8, Sendable {
    /// A regular file: counted.
    case file
    /// A directory: descended into.
    case directory
    /// Symlinks, devices, FIFOs, sockets, and entries whose attributes could not be read.
    /// Upstream marks these `isSkippable`.
    case skip
}

/// Attributes of one directory entry, as reported by a ``DirectoryLister``.
public struct ListedEntry: Sendable, Equatable {
    public var kind: EntryKind
    /// Bytes allocated on disk (`st_blocks * 512`, or `ATTR_FILE_ALLOCSIZE`); 0 for directories.
    public var allocatedSize: UInt64
    public var device: UInt64
    public var inode: UInt64
    /// Hard links to a file; always 1 for directories.
    public var linkCount: UInt32
    /// `SF_DATALESS`: a cloud placeholder whose content is not on this disk.
    public var isDataless: Bool
    /// `SF_FIRMLINK` (macOS system volume): the directory is really on another volume.
    public var isFirmlink: Bool
    /// APFS clone group (`ATTR_CMNEXT_CLONEID`): files on one device with the same ID share all
    /// of their data. Writing to a clone gives it a new ID. 0 when the file system doesn't say.
    public var cloneID: UInt64
    /// Files in the clone group (`ATTR_CMNEXT_CLONE_REFCNT`): 1 when not shared, 0 when unknown.
    public var cloneCount: UInt32

    public init(kind: EntryKind, allocatedSize: UInt64 = 0, device: UInt64 = 0, inode: UInt64 = 0,
                linkCount: UInt32 = 1, isDataless: Bool = false, isFirmlink: Bool = false,
                cloneID: UInt64 = 0, cloneCount: UInt32 = 0) {
        self.kind = kind
        self.allocatedSize = allocatedSize
        self.device = device
        self.inode = inode
        self.linkCount = linkCount
        self.isDataless = isDataless
        self.isFirmlink = isFirmlink
        self.cloneID = cloneID
        self.cloneCount = cloneCount
    }
}

/// Lists one directory at a time. Each scan worker owns one lister (they keep buffers).
public protocol DirectoryLister: AnyObject {
    /// Lists `path`, calling `body` once per entry (never for "." or ".."). The name buffer is
    /// only valid during the call. `body` returns `false` to stop early (cancellation).
    /// - Returns: 0 on success, otherwise the `errno` that prevented listing the directory.
    func list(path: UnsafePointer<CChar>, _ body: (UnsafeRawBufferPointer, ListedEntry) -> Bool) -> Int32
}

/// Mode bits are the same on every POSIX system we target; spelled out because the `S_IS*`
/// macros are not imported into Swift.
enum FileMode {
    static let typeMask: UInt32 = 0o170000
    static let directory: UInt32 = 0o040000
    static let regular: UInt32 = 0o100000
}

/// BSD file flags (sys/stat.h); not present on Linux, so defined here.
enum BSDFileFlags {
    static let dataless: UInt32 = 0x4000_0000 // SF_DATALESS
    static let firmlink: UInt32 = 0x0080_0000 // SF_FIRMLINK
}

public enum ListerKind: Sendable {
    /// `getattrlistbulk` on macOS, POSIX elsewhere.
    case automatic
    case posix
    #if canImport(Darwin)
    case bulkAttributes
    #endif

    func make() -> any DirectoryLister {
        switch self {
        case .posix:
            return POSIXLister()
        #if canImport(Darwin)
        case .bulkAttributes, .automatic:
            return BulkAttributeLister()
        #else
        case .automatic:
            return POSIXLister()
        #endif
        }
    }
}
