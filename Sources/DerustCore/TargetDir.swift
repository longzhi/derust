import Foundation

/// Where a Cargo target directory comes from.
public enum Source: String, Sendable, CaseIterable {
    case claudeWorktree
    case codexWorktree
    case mainRepo

    /// Classifies a path by the worktree layout that Claude and Codex use.
    public static func classify(_ path: String) -> Source {
        if path.contains("/.claude/worktrees/") { return .claudeWorktree }
        if path.contains("/.codex/worktrees/") { return .codexWorktree }
        return .mainRepo
    }
}

/// One Cargo `target` directory found on disk.
public struct TargetDir: Identifiable, Hashable, Sendable {
    public var id: String { path.path }
    /// The `target` directory itself.
    public let path: URL
    public let source: Source
    /// Latest build activity found in the directory.
    public let lastModified: Date
    /// True when the project is a git worktree whose metadata no longer exists.
    public let isOrphanWorktree: Bool
    public var sizeBytes: Int64?
    public var incrementalBytes: Int64?

    public init(path: URL, source: Source, lastModified: Date, isOrphanWorktree: Bool,
                sizeBytes: Int64? = nil, incrementalBytes: Int64? = nil) {
        self.path = path
        self.source = source
        self.lastModified = lastModified
        self.isOrphanWorktree = isOrphanWorktree
        self.sizeBytes = sizeBytes
        self.incrementalBytes = incrementalBytes
    }

    /// The directory that holds `target` (the Cargo project or workspace root).
    public var projectPath: URL { path.deletingLastPathComponent() }

    public func isStale(days: Int, now: Date = Date()) -> Bool {
        isOrphanWorktree || now.timeIntervalSince(lastModified) > Double(days) * 86_400
    }
}
