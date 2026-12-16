// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

// Scans a folder and reports time, totals and memory, for comparing listers and checking
// against `du -sk` (docs/spikes.md, spike a).
//
// Usage: swift run -c release --package-path Packages/FilelightCore filelight-bench <folder>
//        [--lister posix|bulk] [--threads N] [--repeat N]

import FilelightCore
import Foundation

@main
struct Bench {
    static func main() async {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var lister = ListerKind.automatic
        var threads = ProcessInfo.processInfo.activeProcessorCount
        var repeats = 1
        var path: String?

        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            switch argument {
            case "--lister":
                switch arguments.first {
                case "posix": lister = .posix
                #if canImport(Darwin)
                case "bulk": lister = .bulkAttributes
                #endif
                default: fail("--lister takes posix or bulk")
                }
                arguments.removeFirst()
            case "--threads":
                guard let value = arguments.first.flatMap(Int.init), value > 0 else { fail("--threads takes a number") }
                threads = value
                arguments.removeFirst()
            case "--repeat":
                guard let value = arguments.first.flatMap(Int.init), value > 0 else { fail("--repeat takes a number") }
                repeats = value
                arguments.removeFirst()
            default:
                path = argument
            }
        }
        guard let path else { fail("usage: filelight-bench <folder> [--lister posix|bulk] [--threads N] [--repeat N]") }

        let root = FileTree.normalise((path as NSString).expandingTildeInPath)
        let skip = ScanPlanner.skipPaths(forScanning: root, settings: ScanSettings(), mounts: MountTable.current())
        let options = ScanOptions(skipPaths: skip, threadCount: threads, lister: lister)
        print("folder: \(root)  lister: \(lister)  threads: \(threads)  skipped: \(skip.sorted())")

        for run in 1 ... repeats {
            let clock = ContinuousClock()
            let start = clock.now
            do {
                let result = try await ScanEngine.scan(path: root, options: options)
                let elapsed = clock.now - start
                let tree = result.tree
                let entries = tree.descendantCount(tree.root)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                print("""
                run \(run): \(String(format: "%.3f", seconds)) s, \(entries) entries \
                (\(Int(Double(entries) / max(seconds, 1e-9))) per s), \
                \(tree.size(tree.root)) bytes = \(tree.size(tree.root) / 1024) KiB (compare du -sk), \
                \(result.unreadable.count) unreadable
                tree storage: \(tree.storageBytes) bytes = \
                \(String(format: "%.1f", Double(tree.storageBytes) / Double(max(entries, 1)))) bytes per entry; \
                peak resident: \(peakResidentBytes() / 1_048_576) MiB
                """)
            } catch {
                print("run \(run): failed: \(error)")
            }
        }
    }

    static func peakResidentBytes() -> Int {
        var usage = rusage()
        #if canImport(Darwin)
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss) // bytes on Darwin
        #else
        getrusage(RUSAGE_SELF.rawValue, &usage) // an enum in Glibc
        return Int(usage.ru_maxrss) * 1024 // KiB on Linux
        #endif
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(2)
    }
}
