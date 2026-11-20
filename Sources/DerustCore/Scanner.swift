import Foundation

/// Finds Cargo target directories under a set of root directories.
public enum Scanner {
    /// Name part that marks a directory as moved aside for deletion.
    public static let trashMarker = ".derust-trash-"

    public static var defaultRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent("workspace"),
                home.appendingPathComponent(".codex/worktrees")]
    }

    public struct Result: Sendable {
        public var targets: [TargetDir] = []
        /// Trash directories left by an earlier, interrupted deletion.
        public var leftovers: [URL] = []
    }

    /// Directory names that never contain Cargo projects worth a visit.
    static let skippedNames: Set<String> = [
        "node_modules", "Library", ".build", "build", "dist", "Pods",
        "DerivedData", "venv", "__pycache__", "vendor",
    ]
    /// Hidden directories that can hold worktrees. Other hidden directories are skipped.
    static let allowedHidden: Set<String> = [".claude", ".codex"]

    public static func scan(roots: [URL], maxDepth: Int = 8) -> Result {
        var result = Result()
        var seen = Set<String>()
        for root in roots {
            walk(root.standardizedFileURL, depth: 0, maxDepth: maxDepth, into: &result, seen: &seen)
        }
        return result
    }

    private static func walk(_ dir: URL, depth: Int, maxDepth: Int,
                             into result: inout Result, seen: inout Set<String>) {
        guard depth <= maxDepth else { return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: []) else { return }

        for child in children {
            guard let values = try? child.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let name = child.lastPathComponent

            if name.contains(trashMarker) {
                result.leftovers.append(child)
                continue
            }
            if name == "target" {
                if isCargoTarget(child), seen.insert(child.path).inserted {
                    result.targets.append(makeTarget(child))
                }
                continue  // Never descend into a target directory.
            }
            if name == ".git" || skippedNames.contains(name) { continue }
            if name.hasPrefix("."), !allowedHidden.contains(name) { continue }
            walk(child, depth: depth + 1, maxDepth: maxDepth, into: &result, seen: &seen)
        }
    }

    /// Cargo writes `CACHEDIR.TAG` into every target directory it creates.
    static func isCargoTarget(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("CACHEDIR.TAG").path)
    }

    static func makeTarget(_ dir: URL) -> TargetDir {
        TargetDir(path: dir,
                  source: Source.classify(dir.path),
                  lastModified: lastActivity(of: dir),
                  isOrphanWorktree: isOrphanWorktree(dir.deletingLastPathComponent()))
    }

    /// Latest modification time of the directories that change on every build.
    static func lastActivity(of target: URL) -> Date {
        let fm = FileManager.default
        var candidates = [target]
        for profile in profileDirs(in: target) {
            candidates.append(profile)
            for name in ["incremental", ".fingerprint", "deps"] {
                candidates.append(profile.appendingPathComponent(name))
            }
        }
        let dates = candidates.compactMap {
            (try? fm.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
        }
        return dates.max() ?? .distantPast
    }

    /// Profile directories such as `debug`, `release`, and `<triple>/debug`.
    /// A profile directory is one that holds a `.cargo-lock` file.
    public static func profileDirs(in target: URL) -> [URL] {
        let fm = FileManager.default
        func subdirs(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        func isProfile(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.appendingPathComponent(".cargo-lock").path)
        }
        var result: [URL] = []
        for level1 in subdirs(target) {
            if isProfile(level1) { result.append(level1); continue }
            result.append(contentsOf: subdirs(level1).filter(isProfile))
        }
        return result
    }

    /// Incremental compilation caches inside a target directory.
    public static func incrementalDirs(in target: URL) -> [URL] {
        profileDirs(in: target)
            .map { $0.appendingPathComponent("incremental") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Looks up to the nearest `.git`. A worktree has a `.git` file with a
    /// `gitdir:` line; if that gitdir is gone, git no longer knows the worktree.
    static func isOrphanWorktree(_ project: URL) -> Bool {
        var dir = project
        for _ in 0..<5 {
            let git = dir.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isDir) {
                if isDir.boolValue { return false }
                guard let text = try? String(contentsOf: git, encoding: .utf8),
                      let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") })
                else { return false }
                let path = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                let gitdir = URL(fileURLWithPath: path, relativeTo: dir).standardizedFileURL
                return !FileManager.default.fileExists(atPath: gitdir.path)
            }
            dir.deleteLastPathComponent()
        }
        return false
    }
}
