// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

#if canImport(Darwin)
import Darwin

/// Lists directories with `getattrlistbulk(2)`, which returns the attributes of many entries per
/// system call instead of one `fstatat` per entry. This is the default lister on macOS.
///
/// Buffer layout per entry (getattrlist(2), getattrlistbulk(2)):
/// - `u_int32_t` length of the whole entry
/// - `attribute_set_t` returned attributes (always first because ATTR_CMN_RETURNED_ATTRS is requested)
/// - `u_int32_t` ATTR_CMN_ERROR ("will be after ATTR_CMN_RETURNED_ATTRS")
/// - the remaining common attributes in the order the man page lists them, then file attributes
///
/// - with `FSOPT_ATTR_CMN_EXTENDED`, the extended common attributes (`forkattr`) after those
///
/// `FSOPT_PACK_INVAL_ATTRS` makes every requested attribute present (invalid ones hold default
/// values), so the layout is fixed. Attributes are only 4-byte aligned, hence `loadUnaligned`.
public final class BulkAttributeLister: DirectoryLister {
    private static let bufferSize = 256 * 1024
    private let buffer: UnsafeMutableRawPointer
    /// Asks for APFS clone IDs and counts, so clones can be counted once. Turned off for the rest
    /// of the scan if the kernel rejects the request (attributes it doesn't know give EINVAL).
    private var requestsCloneAttributes = true

    public init() {
        buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.bufferSize, alignment: 8)
    }

    deinit {
        buffer.deallocate()
    }

    private static func bits<T: BinaryInteger>(_ value: T) -> attrgroup_t {
        attrgroup_t(truncatingIfNeeded: value)
    }

    /// Extended common attributes, in buffer order: `u_int64_t` clone ID, `u_int32_t` clone count.
    private static let cloneAttributes = bits(ATTR_CMNEXT_CLONEID) | bits(ATTR_CMNEXT_CLONE_REFCNT)

    private static func request(withClones: Bool) -> attrlist {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = bits(ATTR_CMN_RETURNED_ATTRS) | bits(ATTR_CMN_ERROR)
            | bits(ATTR_CMN_NAME) | bits(ATTR_CMN_DEVID) | bits(ATTR_CMN_OBJTYPE)
            | bits(ATTR_CMN_FLAGS) | bits(ATTR_CMN_FILEID)
        request.fileattr = bits(ATTR_FILE_LINKCOUNT) | bits(ATTR_FILE_ALLOCSIZE)
        if withClones { request.forkattr = cloneAttributes }
        return request
    }

    private static func options(withClones: Bool) -> UInt64 {
        var options = UInt64(truncatingIfNeeded: FSOPT_PACK_INVAL_ATTRS) | UInt64(truncatingIfNeeded: FSOPT_NOFOLLOW)
        if withClones { options |= UInt64(truncatingIfNeeded: FSOPT_ATTR_CMN_EXTENDED) }
        return options
    }

    // vtype values from sys/vnode.h
    private static let typeRegular: UInt32 = 1 // VREG
    private static let typeDirectory: UInt32 = 2 // VDIR

    public func list(path: UnsafePointer<CChar>, _ body: (UnsafeRawBufferPointer, ListedEntry) -> Bool) -> Int32 {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno }
        defer { close(fd) }

        var withClones = requestsCloneAttributes
        var listedAny = false
        var request = Self.request(withClones: withClones)

        while true {
            let count = getattrlistbulk(fd, &request, buffer, Self.bufferSize, Self.options(withClones: withClones))
            if count < 0 {
                if errno == EINTR { continue }
                if errno == EINVAL, withClones, !listedAny {
                    requestsCloneAttributes = false
                    withClones = false
                    request = Self.request(withClones: false)
                    continue
                }
                return errno
            }
            if count == 0 { return 0 }
            listedAny = true

            var entryStart = UnsafeRawPointer(buffer)
            for _ in 0 ..< Int(count) {
                let length = Int(entryStart.loadUnaligned(as: UInt32.self))
                defer { entryStart += length }

                var cursor = entryStart + MemoryLayout<UInt32>.size
                let returned = cursor.loadUnaligned(as: attribute_set_t.self)
                cursor += MemoryLayout<attribute_set_t>.size

                let entryError = cursor.loadUnaligned(as: UInt32.self)
                cursor += MemoryLayout<UInt32>.size

                // ATTR_CMN_NAME: attrreference_t, offset relative to the reference itself
                let nameReference = cursor
                let nameOffset = Int(nameReference.loadUnaligned(as: Int32.self))
                let nameLengthWithNUL = Int(nameReference.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                cursor += MemoryLayout<attrreference_t>.size

                let device = cursor.loadUnaligned(as: Int32.self) // dev_t
                cursor += MemoryLayout<Int32>.size
                let objectType = cursor.loadUnaligned(as: UInt32.self) // fsobj_type_t
                cursor += MemoryLayout<UInt32>.size
                let fileFlags = cursor.loadUnaligned(as: UInt32.self) // st_flags
                cursor += MemoryLayout<UInt32>.size
                let fileID = cursor.loadUnaligned(as: UInt64.self)
                cursor += MemoryLayout<UInt64>.size

                // File attributes. Directory entries carry no file-attribute group at all, even
                // with FSOPT_PACK_INVAL_ATTRS (seen on macOS 26), so only read them for the rest.
                var linkCount: UInt32 = 1
                var allocatedSize: Int64 = 0
                var cloneID: UInt64 = 0
                var cloneCount: UInt32 = 0
                if objectType != Self.typeDirectory {
                    linkCount = cursor.loadUnaligned(as: UInt32.self)
                    cursor += MemoryLayout<UInt32>.size
                    allocatedSize = cursor.loadUnaligned(as: Int64.self) // off_t
                    cursor += MemoryLayout<Int64>.size
                    let cloneBytes = MemoryLayout<UInt64>.size + MemoryLayout<UInt32>.size
                    if withClones, cursor + cloneBytes <= entryStart + length,
                       returned.forkattr & Self.cloneAttributes == Self.cloneAttributes {
                        cloneID = cursor.loadUnaligned(as: UInt64.self)
                        cloneCount = cursor.loadUnaligned(fromByteOffset: MemoryLayout<UInt64>.size, as: UInt32.self)
                    }
                }

                let nameLength = max(0, nameLengthWithNUL - 1)
                let name = UnsafeRawBufferPointer(start: nameReference + nameOffset, count: nameLength)

                let hasName = returned.commonattr & Self.bits(ATTR_CMN_NAME) != 0
                guard hasName, nameLength > 0 else { continue }

                let entry: ListedEntry
                if entryError != 0 || returned.commonattr & Self.bits(ATTR_CMN_OBJTYPE) == 0 {
                    entry = ListedEntry(kind: .skip)
                } else {
                    let kind: EntryKind
                    switch objectType {
                    case Self.typeDirectory: kind = .directory
                    case Self.typeRegular: kind = .file
                    default: kind = .skip // VLNK, VBLK, VCHR, VSOCK, VFIFO ...
                    }
                    let hasSize = kind == .file && returned.fileattr & Self.bits(ATTR_FILE_ALLOCSIZE) != 0
                    entry = ListedEntry(
                        kind: kind,
                        allocatedSize: hasSize ? UInt64(max(0, allocatedSize)) : 0,
                        device: UInt64(UInt32(bitPattern: device)),
                        inode: fileID,
                        linkCount: max(1, linkCount),
                        isDataless: fileFlags & BSDFileFlags.dataless != 0,
                        isFirmlink: fileFlags & BSDFileFlags.firmlink != 0,
                        cloneID: cloneID,
                        cloneCount: cloneCount
                    )
                }
                if !body(name, entry) { return 0 }
            }
        }
    }
}

/// Stops the calling thread from downloading cloud placeholders (iCloud Drive, File Provider)
/// while it reads attributes. Only the scan worker threads use this; the rest of the app keeps
/// the default so Quick Look and Open still fetch content on demand.
enum DatalessPolicy {
    static func disableMaterialisationForCurrentThread() {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                           IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }
}
#endif
