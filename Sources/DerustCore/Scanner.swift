import Foundation

/// Finds files and directories that can use substantial disk space.
public enum Scanner {
    /// Name part that marks a directory as moved aside for deletion.
    public static let trashMarker = ".derust-trash-"

    public static var defaultRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["workspace", ".codex/worktrees", "Models"].map { home.appendingPathComponent($0) }
    }

    public struct Result: Sendable {
        public var targets: [DiskItem] = []
        /// Cargo target directories left by an interrupted deletion.
        public var leftovers: [URL] = []
    }

    static let skippedNames: Set<String> = [
        "node_modules", "Library", ".build", "build", "dist", "Pods",
        "DerivedData", "venv", "__pycache__", "vendor",
    ]
    static let allowedHidden: Set<String> = [".claude", ".codex", ".yarn"]
    private static let entryKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
    private static let modelExtensions: Set<String> = ["safetensors", "gguf", "onnx", "tflite", "mlmodel"]
    private static let checkpointExtensions: Set<String> = ["ckpt", "pt", "pth"]

    public static func scan(roots: [URL], maxDepth: Int = 8) -> Result {
        scan(roots: roots, maxDepth: maxDepth, known: [:])
    }

    public static func scanIncludingKnownLocations(roots: [URL], maxDepth: Int = 8,
                                                   home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                                   environment: [String: String] = ProcessInfo.processInfo.environment) -> Result {
        let home = canonicalURL(home) ?? home
        return scan(roots: roots, maxDepth: maxDepth, known: knownLocations(home: home, environment: environment))
    }

    private static func scan(roots: [URL], maxDepth: Int, known: [String: DiskItemKind]) -> Result {
        var result = Result()
        var seen = Set<String>()
        let allRoots = roots + known.keys.map { URL(fileURLWithPath: $0) }
        let orderedRoots = allRoots.compactMap { root -> URL? in
            guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
            else { return nil }
            return canonicalURL(root)
        }
        for root in Set(orderedRoots).sorted(by: { $0.pathComponents.count < $1.pathComponents.count }) {
            var ancestor = root
            while ancestor.pathComponents.count > 1 && !seen.contains(ancestor.path) {
                ancestor.deleteLastPathComponent()
            }
            guard !seen.contains(ancestor.path) else { continue }
            walk(root, depth: -1, maxDepth: maxDepth, known: known, into: &result, seen: &seen)
        }
        return result
    }

    private static func walk(_ url: URL, depth: Int, maxDepth: Int, known: [String: DiskItemKind],
                             into result: inout Result, seen: inout Set<String>) {
        guard depth <= maxDepth,
              let values = try? url.resourceValues(forKeys: entryKeys), values.isSymbolicLink == false
        else { return }
        let name = url.lastPathComponent
        if values.isDirectory == true, let marker = name.range(of: trashMarker),
           name[marker.upperBound...].count == 8, name.suffix(8).allSatisfy(\.isHexDigit),
           isCargoTarget(url) {
            if seen.insert(url.path).inserted { result.leftovers.append(url) }
            return
        }
        if let kind = classify(url, values: values, known: known) {
            if seen.insert(url.path).inserted {
                result.targets.append(kind == .cargo ? makeTarget(url) : DiskItem(
                    path: url, kind: kind, source: Source.classify(url.path),
                    lastModified: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                        ?? .distantPast,
                    isOrphanWorktree: false))
            }
            return
        }
        guard values.isDirectory == true, depth < maxDepth else { return }
        if depth >= 0 {
            guard name != "target", name != ".git", !skippedNames.contains(name),
                  !name.hasPrefix(".") || allowedHidden.contains(name) else { return }
        }
        let children = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: Array(entryKeys))) ?? []
        for child in children {
            walk(child, depth: depth + 1, maxDepth: maxDepth, known: known, into: &result, seen: &seen)
        }
    }

    private static func classify(_ url: URL, values: URLResourceValues,
                                 known: [String: DiskItemKind]) -> DiskItemKind? {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        if values.isDirectory == true {
            if let kind = known[url.path] { return kind }
            if isCargoTarget(url) { return .cargo }
            if ext == "mlpackage" || ext == "mlmodelc" { return .modelWeights }
            let parent = url.deletingLastPathComponent()
            if name == "node_modules", hasFile("package.json", in: parent) || hasFile("pnpm-workspace.yaml", in: parent) {
                return .nodeDependencies
            }
            if name == "cache", parent.lastPathComponent == ".yarn",
               hasFile("package.json", in: parent.deletingLastPathComponent()) {
                return .nodeCache("Yarn")
            }
            if hasFile("pyvenv.cfg", in: url) { return .pythonEnvironment }
        } else if values.isRegularFile == true {
            if modelExtensions.contains(ext) { return .modelWeights }
            let probableWeights = checkpointExtensions.contains(ext)
                || (ext == "bin" && (name.hasPrefix("pytorch_model") || name.hasPrefix("diffusion_pytorch_model")))
            if probableWeights, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 >= 1_048_576 {
                return .modelWeights
            }
        }
        return nil
    }

    static func hasEntry(_ name: String, in dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
    }

    // Directory enumeration can return /private/var for a root supplied as /var.
    static func canonicalURL(_ url: URL) -> URL? {
        guard let path = realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }

    static func hasFile(_ name: String, in dir: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    /// Cargo writes `CACHEDIR.TAG` into every target directory it creates, whatever
    /// `CARGO_TARGET_DIR` names it. Other tools write the same file, so check its text.
    static func isCargoTarget(_ dir: URL) -> Bool {
        let tag = dir.appendingPathComponent("CACHEDIR.TAG")
        guard hasFile("CACHEDIR.TAG", in: dir),
              let text = try? String(contentsOf: tag, encoding: .utf8) else { return false }
        return text.contains("created by cargo")
    }

    static func makeTarget(_ dir: URL) -> DiskItem {
        DiskItem(path: dir,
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
