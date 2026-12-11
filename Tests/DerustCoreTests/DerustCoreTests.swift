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

    /// The tag that Cargo writes into each target directory.
    static let cargoTag = "Signature: 8a477f597d28d172789f06886806bc55\n"
        + "# This file is a cache directory tag created by cargo.\n"

    /// A Cargo target dir with a debug profile and an incremental cache.
    func cargoTarget(_ project: String, dir: String = "target") throws {
        try file("\(project)/Cargo.toml")
        try file("\(project)/\(dir)/CACHEDIR.TAG", Self.cargoTag)
        try file("\(project)/\(dir)/debug/.cargo-lock", "")
        try file("\(project)/\(dir)/debug/deps/libfoo.rlib", String(repeating: "a", count: 10_000))
        try file("\(project)/\(dir)/debug/incremental/foo-1/s.bin", String(repeating: "b", count: 10_000))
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
        try f.file("ws/app/target.derust-trash-A1B2C3D4/CACHEDIR.TAG", Fixture.cargoTag)
        try f.file("ws/app/models.derust-trash-A1B2C3D4/old")
        try f.file("ws/app/target.derust-trash-01234567/old")

        let result = Scanner.scan(roots: [f.url("ws"), f.url(".codex/worktrees")])
        let found = Dictionary(uniqueKeysWithValues: result.targets.map {
            ($0.projectPath.lastPathComponent, $0.source)
        })
        #expect(found == ["app": .mainRepo, "wt1": .claudeWorktree, "svc": .codexWorktree])
        #expect(result.leftovers.map(\.lastPathComponent) == ["target.derust-trash-A1B2C3D4"])
    }

    @Test func findsTargetsWithCustomNames() throws {
        let f = try Fixture()
        try f.cargoTarget("ws/os", dir: "target-linux")           // CARGO_TARGET_DIR=target-linux
        try f.cargoTarget("ws/os", dir: "target")
        try f.file("ws/os/target-linux.derust-trash-A1B2C3D4/CACHEDIR.TAG", Fixture.cargoTag)
        try f.file("ws/tool/build/CACHEDIR.TAG", "Signature: 8a477f597d28d172789f06886806bc55\n")

        let result = Scanner.scan(roots: [f.url("ws")])
        #expect(Set(result.targets.map(\.path.lastPathComponent)) == ["target", "target-linux"])
        #expect(result.targets.allSatisfy { $0.projectPath.lastPathComponent == "os" })
        #expect(result.leftovers.map(\.lastPathComponent) == ["target-linux.derust-trash-A1B2C3D4"])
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
        let t = DiskItem(path: URL(fileURLWithPath: "/x/target"), source: .mainRepo,
                          lastModified: now.addingTimeInterval(-3 * 86_400), isOrphanWorktree: false)
        #expect(!t.isStale(days: 7, now: now))
        #expect(t.isStale(days: 2, now: now))
    }

    @Test func findsModelsAndPackageDirectoriesWithoutCountingTheirContentsTwice() throws {
        let f = try Fixture()
        try f.file("models/weights.GGUF")
        try f.file("models/model.pt", String(repeating: "a", count: 1_048_576))
        try f.file("models/small.pth")
        try f.file("models/random.bin", String(repeating: "a", count: 1_048_576))
        try f.file("models/Core.mlpackage/data/weights.safetensors")
        try f.file("project/package.json", "{}")
        try f.file("project/node_modules/lib/weights.onnx")
        try f.file("project/.yarn/cache/library.zip")
        try f.file("project/.venv/pyvenv.cfg")
        try f.file("project/.venv/lib/weights.safetensors")
        try f.file("other/node_modules/readme.txt")
        try f.fm.createSymbolicLink(at: f.url("models/link.gguf"), withDestinationURL: f.url("models/weights.GGUF"))
        try f.fm.createSymbolicLink(at: f.url("linked-models"), withDestinationURL: f.url("models"))

        let result = Scanner.scan(roots: [f.url("project/.venv/lib"), f.url("models"), f.root, f.url("linked-models")])
        let items = Dictionary(uniqueKeysWithValues: result.targets.map { ($0.path.lastPathComponent, $0.kind) })
        #expect(items == [
            "weights.GGUF": .modelWeights, "model.pt": .modelWeights, "Core.mlpackage": .modelWeights,
            "node_modules": .nodeDependencies, "cache": .nodeCache("Yarn"), ".venv": .pythonEnvironment,
        ], "\(result.targets.map(\.id))")
        #expect(result.targets.allSatisfy { !$0.isStale(days: 1, now: .distantFuture) })
    }

    @Test func findsKnownStoresAndCaches() throws {
        let f = try Fixture()
        try f.file("home/.cache/huggingface/hub/models--org--example/snapshots/v1/weights.safetensors")
        try f.file("home/.cache/huggingface/hub/datasets--org--example/blobs/data")
        try f.file("home/.cache/huggingface/hub/blobs/.huggingface-shared-blobs", "1")
        try f.file("ollama/blobs/blob")
        try f.file("ollama/manifests/registry.ollama.ai/library/nomic-embed-text/latest")
        try f.file("ollama/manifests/registry.ollama.ai/org/demo/q4")
        try f.file("ollama/manifests/unrelated")
        try f.file("home/Library/Caches/pip/wheels/library.whl")
        try f.file("home/.cache/uv/CACHEDIR.TAG")
        try f.file("home/.cache/uv/archive-v0/library")
        try f.file("home/.npm/_cacache/content-v2/package")
        try f.file("home/Library/pnpm/store/v10/package")
        try f.file("home/.yarn/berry/cache/package.zip")
        try f.file("home/.bun/install/cache/package")

        let result = Scanner.scanIncludingKnownLocations(roots: [], home: f.url("home"),
                                                          environment: ["OLLAMA_MODELS": f.url("ollama").path])
        let kinds = Set(result.targets.map(\.kind))
        #expect(kinds == [
            .modelStore("Ollama", modelNames: ["nomic-embed-text:latest", "org/demo:q4"]),
            .modelStore("Hugging Face · org/example"), .modelStore("Hugging Face · 共享存储"),
            .pythonCache("pip"), .uvCache, .nodeCache("npm"), .nodeCache("pnpm"),
            .nodeCache("Yarn"), .nodeCache("Bun"),
        ])
        #expect(result.targets.count == kinds.count)
        #expect(result.targets.allSatisfy { $0.kind.canMoveToTrash })
    }

    @Test func measuresModelFilesAndPackages() async throws {
        let f = try Fixture()
        try f.file("weights.gguf", String(repeating: "m", count: 10_000))
        try f.file("weights.mlpackage/data", String(repeating: "m", count: 10_000))
        let targets = Scanner.scan(roots: [f.root]).targets
        #expect(targets.count == 2)
        await Sizer.measure(targets) { item in
            #expect((item.sizeBytes ?? 0) > 0)
            #expect(item.incrementalBytes == nil)
        }
    }
}

@Suite struct CleanerTests {
    @Test func movesModelStoreToTrashButNotCargoTargets() throws {
        let f = try Fixture()
        try f.file("ollama/blobs/sha256-1")
        let path = try #require(Scanner.canonicalURL(f.url("ollama")))
        let cargo = DiskItem(path: path, kind: .cargo, source: .mainRepo,
                             lastModified: .now, isOrphanWorktree: false)
        #expect(throws: CocoaError.self) { try Cleaner.moveToTrash(cargo) }
        #expect(f.fm.fileExists(atPath: path.path))

        let store = DiskItem(path: path, kind: .modelStore("Ollama"), source: .mainRepo,
                             lastModified: .now, isOrphanWorktree: false)
        let moved = try Cleaner.moveToTrash(store)
        let destination = try #require(moved)
        defer { try? f.fm.removeItem(at: destination) }
        #expect(!f.fm.fileExists(atPath: path.path))
        #expect(f.fm.fileExists(atPath: destination.appendingPathComponent("blobs/sha256-1").path))
    }

    @Test func onlyTheHuggingFaceBlobStoreIsShared() {
        #expect(DiskItemKind.modelStore(DiskItemKind.sharedHuggingFaceStore).isSharedStore)
        #expect(!DiskItemKind.modelStore("Hugging Face · org/example").isSharedStore)
        #expect(!DiskItemKind.modelStore("Ollama", modelNames: ["a"]).isSharedStore)
        #expect(!DiskItemKind.uvCache.isSharedStore)
    }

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
