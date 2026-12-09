import Foundation

/// Where a project directory comes from.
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

public enum DiskItemKind: Hashable, Sendable {
    case cargo
    case modelWeights
    case modelStore(String, modelNames: [String] = [])
    case pythonEnvironment
    case pythonCache(String)
    case uvCache
    case nodeDependencies
    case nodeCache(String)

    /// Title of the Hugging Face blob store that several model repositories share.
    public static let sharedHuggingFaceStore = "Hugging Face · 共享存储"

    /// Cargo targets are deleted in place. All other items go to the Trash.
    public var canMoveToTrash: Bool { self != .cargo }

    /// True when other items keep links into this directory, so removing it breaks them.
    public var isSharedStore: Bool { self == .modelStore(Self.sharedHuggingFaceStore) }
}

/// A file or directory found on disk.
public struct DiskItem: Identifiable, Hashable, Sendable {
    public var id: String { path.path }
    public let path: URL
    public let kind: DiskItemKind
    public let source: Source
    /// Latest build activity found in the directory.
    public let lastModified: Date
    /// True when the project is a git worktree whose metadata no longer exists.
    public let isOrphanWorktree: Bool
    public var sizeBytes: Int64?
    public var incrementalBytes: Int64?

    public init(path: URL, kind: DiskItemKind = .cargo, source: Source, lastModified: Date, isOrphanWorktree: Bool,
                sizeBytes: Int64? = nil, incrementalBytes: Int64? = nil) {
        self.path = path
        self.kind = kind
        self.source = source
        self.lastModified = lastModified
        self.isOrphanWorktree = isOrphanWorktree
        self.sizeBytes = sizeBytes
        self.incrementalBytes = incrementalBytes
    }

    /// The parent directory of the item.
    public var projectPath: URL { path.deletingLastPathComponent() }

    public func isStale(days: Int, now: Date = Date()) -> Bool {
        kind == .cargo && (isOrphanWorktree || now.timeIntervalSince(lastModified) > Double(days) * 86_400)
    }
}
