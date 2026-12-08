import Foundation

public enum CleanMode: Sendable {
    /// Remove only incremental compilation caches.
    case incremental
    /// Remove the whole target directory (same effect as `cargo clean`).
    case full
}

public enum CleanError: Error, Equatable {
    /// A cargo process holds the build lock.
    case locked
}

/// Moves non-Cargo items to the Trash. Removes Cargo target directories in two steps:
/// 1. `moveAside` renames them on the same volume. This is instant.
/// 2. `purge` deletes the renamed directories, which can take a long time.
public enum Cleaner {
    @discardableResult
    public static func moveToTrash(_ item: DiskItem) throws -> URL? {
        guard item.kind.canMoveToTrash else { throw CocoaError(.fileWriteNoPermission) }
        let path = item.path
        guard Scanner.canonicalURL(path)?.path == path.path else {
            throw CocoaError(.fileWriteNoPermission)
        }
        var destination: NSURL?
        try FileManager.default.trashItem(at: path, resultingItemURL: &destination)
        return destination as URL?
    }

    /// Renames what `mode` removes and returns the renamed paths for `purge`.
    /// Holds every cargo build lock in the target during the rename, so a build
    /// cannot start in the middle. Throws `CleanError.locked` if a build is running.
    public static func moveAside(_ target: URL, mode: CleanMode) throws -> [URL] {
        let locks = try acquireLocks(in: target)
        defer { locks.forEach { flock($0, LOCK_UN); close($0) } }

        let sources: [URL] = switch mode {
        case .full: [target]
        case .incremental: Scanner.incrementalDirs(in: target)
        }
        var moved: [URL] = []
        for source in sources {
            let name = source.lastPathComponent + Scanner.trashMarker + UUID().uuidString.prefix(8)
            let destination = source.deletingLastPathComponent().appendingPathComponent(name)
            try FileManager.default.moveItem(at: source, to: destination)
            moved.append(destination)
        }
        return moved
    }

    /// Deletes the given directories and reports whether all deletions succeeded.
    @discardableResult
    public static func purge(_ paths: [URL]) -> Bool {
        guard !paths.isEmpty else { return true }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/rm")
        process.arguments = ["-rf"] + paths.map(\.path)
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// True when a cargo process holds a build lock in the target.
    public static func isLocked(_ target: URL) -> Bool {
        guard let locks = try? acquireLocks(in: target) else { return true }
        locks.forEach { flock($0, LOCK_UN); close($0) }
        return false
    }

    /// Takes an exclusive, non-blocking flock on every `.cargo-lock` file.
    /// Cargo uses the same flock on these files while it builds.
    private static func acquireLocks(in target: URL) throws -> [Int32] {
        var held: [Int32] = []
        for profile in Scanner.profileDirs(in: target) {
            let fd = open(profile.appendingPathComponent(".cargo-lock").path, O_RDONLY)
            guard fd >= 0 else { continue }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 {
                close(fd)
                held.forEach { flock($0, LOCK_UN); close($0) }
                throw CleanError.locked
            }
            held.append(fd)
        }
        return held
    }
}
