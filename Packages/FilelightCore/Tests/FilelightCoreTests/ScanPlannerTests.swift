// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import Testing
@testable import FilelightCore

@Suite struct ScanPlannerTests {
    let macMounts = [
        MountPoint(path: "/", fileSystemType: "apfs", isLocal: true),
        MountPoint(path: "/dev", fileSystemType: "devfs", isLocal: true),
        MountPoint(path: "/System/Volumes/VM", fileSystemType: "apfs", isLocal: true),
        MountPoint(path: "/System/Volumes/Data", fileSystemType: "apfs", isLocal: true),
        MountPoint(path: "/Volumes/Backup", fileSystemType: "apfs", isLocal: true),
        MountPoint(path: "/Volumes/NAS", fileSystemType: "smbfs", isLocal: false),
    ]

    @Test func startupDiskSkipsOtherVolumesAndTheDataVolume() {
        let skips = ScanPlanner.skipPaths(forScanning: "/", settings: ScanSettings(skipList: ["/dev", "/net"]),
                                          mounts: macMounts, hasFirmlinkedDataVolume: true)
        #expect(skips == ["/dev", "/net", "/System/Volumes/VM", "/System/Volumes/Data", "/Volumes/Backup", "/Volumes/NAS"])
    }

    @Test func dataVolumeIsSkippedEvenWhenCrossingVolumes() {
        let settings = ScanSettings(scanAcrossMounts: true, scanRemoteMounts: true, skipList: [])
        let skips = ScanPlanner.skipPaths(forScanning: "/", settings: settings, mounts: macMounts, hasFirmlinkedDataVolume: true)
        #expect(skips == ["/System/Volumes/Data"])
    }

    @Test func remoteVolumesFollowTheirOwnSetting() {
        let settings = ScanSettings(scanAcrossMounts: true, scanRemoteMounts: false, skipList: [])
        let skips = ScanPlanner.skipPaths(forScanning: "/Volumes", settings: settings, mounts: macMounts, hasFirmlinkedDataVolume: true)
        #expect(skips == ["/Volumes/NAS"])
    }

    @Test func scanningAVolumeItselfIsAllowed() {
        let skips = ScanPlanner.skipPaths(forScanning: "/Volumes/Backup/", settings: ScanSettings(skipList: []),
                                          mounts: macMounts, hasFirmlinkedDataVolume: true)
        #expect(skips.isEmpty)
        let data = ScanPlanner.skipPaths(forScanning: "/System/Volumes/Data", settings: ScanSettings(skipList: []),
                                         mounts: macMounts, hasFirmlinkedDataVolume: true)
        #expect(data.isEmpty)
    }

    @Test func exclusionsOutsideTheScanAreIgnored() {
        let settings = ScanSettings(skipList: ["/Users/me/Library/Caches/", "/opt", "/Users/me"])
        let skips = ScanPlanner.skipPaths(forScanning: "/Users/me", settings: settings, mounts: [], hasFirmlinkedDataVolume: true)
        #expect(skips == ["/Users/me/Library/Caches"])
    }

    @Test func parsesProcMounts() {
        let text = """
        /dev/sda1 / ext4 rw,relatime 0 0
        server:/export /mnt/nfs nfs4 rw 0 0
        /dev/sdb1 /media/My\\040Disk vfat rw 0 0
        """
        let mounts = MountTable.parseProcMounts(text)
        #expect(mounts == [
            MountPoint(path: "/", fileSystemType: "ext4", isLocal: true),
            MountPoint(path: "/mnt/nfs", fileSystemType: "nfs4", isLocal: false),
            MountPoint(path: "/media/My Disk", fileSystemType: "vfat", isLocal: true),
        ])
    }

    @Test func currentMountTableIncludesRoot() {
        #expect(MountTable.current().contains { $0.path == "/" })
    }
}
