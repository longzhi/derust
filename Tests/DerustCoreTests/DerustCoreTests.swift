import Foundation
import Testing
@testable import DerustCore

/// Builds a fake directory tree in a temporary folder.
final class Fixture {
    let root: URL
    let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("derust-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? fm.removeItem(at: root) }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func file(_ path: String, _ contents: String = "x") throws {
        let u = url(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: u, atomically: true, encoding: .utf8)
    }

    /// A Cargo target dir with a debug profile and an incremental cache.
    func cargoTarget(_ project: String) throws {
        try file("\(project)/Cargo.toml")
        try file("\(project)/target/CACHEDIR.TAG")
        try file("\(project)/target/debug/.cargo-lock", "")
        try file("\(project)/target/debug/deps/libfoo.rlib", String(repeating: "a", count: 10_000))
        try file("\(project)/target/debug/incremental/foo-1/s.bin", String(repeating: "b", count: 10_000))
    }
}

@Suite struct ScannerTests {
    @Test func findsCargoTargetsAndSkipsNoise() throws {
        let f = try Fixture()
        try f.cargoTarget("ws/app")
        try f.cargoTarget("ws/app/.claude/worktrees/wt1")
        try f.cargoTarget(".codex/worktrees/5022/svc")
        try f.file("ws/java/target/classes/A.class")           // No CACHEDIR.TAG.
        try f.cargoTarget("ws/web/node_modules/pkg")           // Skipped directory.
        try f.cargoTarget("ws/.cache/thing")                   // Hidden directory.
        try f.file("ws/app/target.derust-trash-abc/old")       // Leftover.

        let result = Scanner.scan(roots: [f.url("ws"), f.url(".codex/worktrees")])
        let found = Dictionary(uniqueKeysWithValues: result.targets.map {
            ($0.projectPath.lastPathComponent, $0.source)
        })
        #expect(found == ["app": .mainRepo, "wt1": .claudeWorktree, "svc": .codexWorktree])
        #expect(result.leftovers.map(\.lastPathComponent) == ["target.derust-trash-abc"])
    }

    @Test func detectsOrphanWorktree() throws {
        let f = try Fixture()
        try f.file("repo/.git/HEAD")
        try f.cargoTarget("repo/.claude/worktrees/alive")
        try f.file("repo/.git/worktrees/alive/HEAD")
        try f.file("repo/.claude/worktrees/alive/.git", "gitdir: \(f.url("repo/.git/worktrees/alive").path)\n")
        try f.cargoTarget("repo/.claude/worktrees/dead")
        try f.file("repo/.claude/worktrees/dead/.git", "gitdir: \(f.url("repo/.git/worktrees/dead").path)\n")
        try f.cargoTarget("repo")

        let orphan = Dictionary(uniqueKeysWithValues: Scanner.scan(roots: [f.root]).targets.map {
            ($0.projectPath.lastPathComponent, $0.isOrphanWorktree)
        })
        #expect(orphan == ["repo": false, "alive": false, "dead": true])
    }

    @Test func findsProfilesUnderTargetTriple() throws {
        let f = try Fixture()
        try f.cargoTarget("p")
        try f.file("p/target/aarch64-apple-darwin/release/.cargo-lock", "")
        try f.file("p/target/aarch64-apple-darwin/release/incremental/x")
        let incremental = Scanner.incrementalDirs(in: f.url("p/target")).map {
            $0.deletingLastPathComponent().lastPathComponent
        }
        #expect(Set(incremental) == ["debug", "release"])
    }

    @Test func staleness() {
        let now = Date()
        let t = TargetDir(path: URL(fileURLWithPath: "/x/target"), source: .mainRepo,
                          lastModified: now.addingTimeInterval(-3 * 86_400), isOrphanWorktree: false)
        #expect(!t.isStale(days: 7, now: now))
        #expect(t.isStale(days: 2, now: now))
    }
}

@Suite struct CleanerTests {
    @Test func incrementalKeepsTheRest() throws {
        let f = try Fixture()
        try f.cargoTarget("p")
        let target = f.url("p/target")
        #expect(Sizer.diskUsage(Scanner.incrementalDirs(in: target)) > 0)

        let moved = try Cleaner.moveAside(target, mode: .incremental)
        #expect(moved.count == 1)
        #expect(!f.fm.fileExists(atPath: target.appendingPathComponent("debug/incremental").path))
        #expect(f.fm.fileExists(atPath: target.appendingPathComponent("debug/deps/libfoo.rlib").path))

        Cleaner.purge(moved)
        #expect(!f.fm.fileExists(atPath: moved[0].path))
    }

    @Test func fullRemovesTarget() throws {
        let f = try Fixture()
        try f.cargoTarget("p")
        let moved = try Cleaner.moveAside(f.url("p/target"), mode: .full)
        #expect(!f.fm.fileExists(atPath: f.url("p/target").path))
        #expect(moved[0].lastPathComponent.hasPrefix("target" + Scanner.trashMarker))
        Cleaner.purge(moved)
        #expect(try f.fm.contentsOfDirectory(atPath: f.url("p").path) == ["Cargo.toml"])
    }

    @Test func refusesWhileCargoHoldsLock() throws {
        let f = try Fixture()
        try f.cargoTarget("p")
        let target = f.url("p/target")
        // Act as a running cargo build.
        let fd = open(target.appendingPathComponent("debug/.cargo-lock").path, O_RDONLY)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(Cleaner.isLocked(target))
        #expect(throws: CleanError.locked) { try Cleaner.moveAside(target, mode: .full) }
        #expect(f.fm.fileExists(atPath: target.path))

        flock(fd, LOCK_UN); close(fd)
        #expect(!Cleaner.isLocked(target))
    }
}
