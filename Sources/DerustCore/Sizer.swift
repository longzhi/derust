import Foundation

/// Measures disk usage with `du`, which is much faster than walking files in Swift.
public enum Sizer {
    /// Allocated size in bytes of all given paths, summed. Missing paths count as 0.
    public static func diskUsage(_ paths: [URL]) -> Int64 {
        let existing = paths.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return 0 }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk"] + existing.map(\.path)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return 0 }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let kilobytes = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .compactMap { $0.split(separator: "\t").first.flatMap { Int64($0) } }
            .reduce(0, +)
        return kilobytes * 1024
    }

    /// Fills in `sizeBytes` and `incrementalBytes`, a few directories at a time.
    /// Calls `update` as each directory finishes.
    public static func measure(_ targets: [TargetDir], concurrency: Int = 4,
                               update: @escaping @Sendable (TargetDir) async -> Void) async {
        await withTaskGroup(of: TargetDir.self) { group in
            var iterator = targets.makeIterator()
            func addNext() {
                guard var target = iterator.next() else { return }
                group.addTask {
                    target.sizeBytes = diskUsage([target.path])
                    target.incrementalBytes = diskUsage(Scanner.incrementalDirs(in: target.path))
                    return target
                }
            }
            for _ in 0..<concurrency { addNext() }
            for await done in group {
                await update(done)
                addNext()
            }
        }
    }
}

/// Free space on the volume that holds the home directory.
public enum Disk {
    public static func availableBytes(at url: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
