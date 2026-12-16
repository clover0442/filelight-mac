// SPDX-FileCopyrightText: 2003-2004 Max Howell <max.howell@methylblue.com>
// SPDX-FileCopyrightText: 2008-2009 Martin Sandsmark <martin.sandsmark@kde.org>
// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Port of the skip-list part of upstream LocalLister's constructor and LocalLister::readMounts().

import Foundation

#if canImport(Darwin)
import Darwin
#endif

public struct MountPoint: Sendable, Hashable {
    public let path: String
    public let fileSystemType: String
    public let isLocal: Bool

    public init(path: String, fileSystemType: String, isLocal: Bool) {
        self.path = FileTree.normalise(path)
        self.fileSystemType = fileSystemType
        self.isLocal = isLocal
    }
}

public enum MountTable {
    /// The mounted file systems, read fresh each time (upstream re-read mounts on every scan).
    public static func current() -> [MountPoint] {
        #if canImport(Darwin)
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        // `statfs` is also a function on Darwin, so spell the array type through its element.
        var buffer = Array(repeating: statfs(), count: Int(count))
        let filled = buffer.withUnsafeMutableBufferPointer { pointer in
            getfsstat(pointer.baseAddress, Int32(MemoryLayout<statfs>.stride * Int(count)), MNT_NOWAIT)
        }
        guard filled > 0 else { return [] }
        return buffer.prefix(Int(filled)).map { info in
            var info = info
            let path = withUnsafePointer(to: &info.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            let type = withUnsafePointer(to: &info.f_fstypename) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
            }
            return MountPoint(path: path, fileSystemType: type, isLocal: info.f_flags & UInt32(MNT_LOCAL) != 0)
        }
        #else
        guard let text = try? String(contentsOfFile: "/proc/self/mounts", encoding: .utf8) else { return [] }
        return parseProcMounts(text)
        #endif
    }

    /// File systems that live on another machine (used where the kernel gives no MNT_LOCAL flag).
    static let remoteTypes: Set<String> = ["nfs", "nfs4", "cifs", "smb3", "smbfs", "afpfs", "webdav", "fuse.sshfs", "sshfs", "9p", "afs"]

    /// Parses /proc/self/mounts lines: `device mountpoint type options dump pass`.
    static func parseProcMounts(_ text: String) -> [MountPoint] {
        text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count >= 3 else { return nil }
            let path = unescapeOctal(String(fields[1]))
            let type = String(fields[2])
            return MountPoint(path: path, fileSystemType: type, isLocal: !remoteTypes.contains(type))
        }
    }

    /// Mount tables escape space, tab, newline and backslash as \ooo.
    static func unescapeOctal(_ field: String) -> String {
        var bytes: [UInt8] = []
        let source = Array(field.utf8)
        var i = 0
        while i < source.count {
            if source[i] == UInt8(ascii: "\\"), i + 3 < source.count,
               let value = UInt8(String(decoding: source[(i + 1) ... (i + 3)], as: UTF8.self), radix: 8) {
                bytes.append(value)
                i += 4
            } else {
                bytes.append(source[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// The scanning preferences (upstream filelightsettings.kcfg, same names).
public struct ScanSettings: Sendable, Equatable {
    public var scanAcrossMounts: Bool
    public var scanRemoteMounts: Bool
    public var skipList: [String]

    public init(scanAcrossMounts: Bool = false, scanRemoteMounts: Bool = false,
                skipList: [String] = ScanPlanner.defaultSkipList) {
        self.scanAcrossMounts = scanAcrossMounts
        self.scanRemoteMounts = scanRemoteMounts
        self.skipList = skipList
    }
}

public enum ScanPlanner {
    /// Upstream's default was `/dev,/proc,/sys,/root` (Linux). On macOS `/net` and `/home` are
    /// autofs mounts that trigger network lookups when listed.
    #if os(macOS)
    public static let defaultSkipList = ["/dev", "/net", "/home"]
    #else
    public static let defaultSkipList = ["/dev", "/proc", "/sys", "/root"]
    #endif

    /// Since macOS 10.15 "/" is the sealed System volume, and user data on the Data volume is
    /// grafted into it with firmlinks (/Users, /Applications, /Library, /private, ...). Listing
    /// the Data volume's own mount point as well would count every byte twice.
    public static let firmlinkedDataVolume = "/System/Volumes/Data"

    /// Paths the scan of `root` must not descend into.
    public static func skipPaths(forScanning root: String, settings: ScanSettings, mounts: [MountPoint],
                                 hasFirmlinkedDataVolume: Bool = ScanPlanner.isMacOS) -> Set<String> {
        let root = FileTree.normalise(root)
        func isInside(_ path: String) -> Bool {
            let path = FileTree.normalise(path)
            guard path != root else { return false }
            return root == "/" ? path.hasPrefix("/") : path.hasPrefix(root + "/")
        }

        var result = Set(settings.skipList.map(FileTree.normalise).filter(isInside))
        for mount in mounts where isInside(mount.path) {
            if !mount.isLocal {
                if !settings.scanRemoteMounts { result.insert(mount.path) }
            } else if !settings.scanAcrossMounts {
                result.insert(mount.path)
            }
        }
        if hasFirmlinkedDataVolume, isInside(firmlinkedDataVolume) {
            result.insert(firmlinkedDataVolume)
        }
        return result
    }

    public static var isMacOS: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }
}
