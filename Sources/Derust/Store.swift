import DerustCore
import Foundation
import Observation
import UserNotifications

@Observable @MainActor
final class Store {
    var targets: [DiskItem] = []
    var isScanning = false
    var isMeasuring = false
    var freeBytes: Int64?
    /// IDs of targets that are being cleaned right now.
    var busy = Set<DiskItem.ID>()
    var message: String?

    // MARK: Settings (stored in UserDefaults)

    var roots: [String] {
        didSet { defaults.set(roots, forKey: "roots") }
    }
    var thresholdGB: Int {
        didSet { defaults.set(thresholdGB, forKey: "thresholdGB") }
    }
    var staleDays: Int {
        didSet { defaults.set(staleDays, forKey: "staleDays") }
    }

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var lastNotified: Date?

    init() {
        roots = defaults.stringArray(forKey: "roots") ?? Scanner.defaultRoots.map(\.path)
        thresholdGB = defaults.object(forKey: "thresholdGB") as? Int ?? 50
        staleDays = defaults.object(forKey: "staleDays") as? Int ?? 7
        refreshFree()
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkFreeSpace() }
        }
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        checkFreeSpace()
    }

    // MARK: Derived values

    var isLow: Bool { (freeBytes ?? .max) < Int64(thresholdGB) * 1_000_000_000 }
    var isWorking: Bool { isScanning || isMeasuring || !busy.isEmpty }
    var staleTargets: [DiskItem] { targets.filter { $0.isStale(days: staleDays) } }
    var staleBytes: Int64 { staleTargets.compactMap(\.sizeBytes).reduce(0, +) }

    // MARK: Actions

    func refreshFree() { freeBytes = Disk.availableBytes() }

    func scan() {
        guard !isWorking else { return }
        isScanning = true
        message = nil
        let roots = self.roots.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        Task {
            let result = await Task.detached { Scanner.scanIncludingKnownLocations(roots: roots) }.value
            // Finish deletions that an earlier run did not complete.
            Task.detached(priority: .background) { Cleaner.purge(result.leftovers) }

            // Keep sizes from the previous scan until the new ones arrive.
            let old = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0) })
            targets = result.targets.map { t in
                var t = t
                t.sizeBytes = old[t.id]?.sizeBytes
                t.incrementalBytes = old[t.id]?.incrementalBytes
                return t
            }
            sortTargets()
            isScanning = false
            await measure(result.targets)
        }
    }

    private func measure(_ list: [DiskItem]) async {
        isMeasuring = true
        await Sizer.measure(list) { measured in
            await MainActor.run {
                if let i = self.targets.firstIndex(where: { $0.id == measured.id }) {
                    self.targets[i] = measured
                }
            }
        }
        sortTargets()
        isMeasuring = false
    }

    private func sortTargets() {
        targets.sort { ($0.sizeBytes ?? -1, $1.lastModified) > ($1.sizeBytes ?? -1, $0.lastModified) }
    }

    func clean(_ ids: Set<DiskItem.ID>, mode: CleanMode) {
        guard !isWorking else { return }
        let chosen = targets.filter {
            ids.contains($0.id) && (mode == .full ? $0.kind.canClean : $0.kind == .cargo)
        }
        guard !chosen.isEmpty else { return }
        busy.formUnion(chosen.map(\.id))
        message = nil
        Task {
            var locked: [String] = []
            var failed: [String] = []
            var trash: [URL] = []
            var cargoBytes: Int64 = 0
            var trashed = 0
            var purgeFailed = false
            for target in chosen {
                do {
                    if target.kind == .cargo {
                        trash += try await Task.detached { try Cleaner.moveAside(target.path, mode: mode) }.value
                        cargoBytes += apply(mode, to: target)
                    } else {
                        _ = try await Task.detached { try Cleaner.moveToTrash(target) }.value
                        _ = apply(.full, to: target)
                        trashed += 1
                    }
                } catch CleanError.locked {
                    locked.append(target.projectPath.lastPathComponent)
                } catch {
                    failed.append(target.path.lastPathComponent)
                }
            }
            if !trash.isEmpty {
                message = "正在删除 Cargo 构建产物…"
                let paths = trash
                purgeFailed = await Task.detached(priority: .utility) { !Cleaner.purge(paths) }.value
            }
            var status: [String] = []
            if purgeFailed { status.append("部分 Cargo 构建产物删除失败。") }
            else if !trash.isEmpty { status.append("已清理 Cargo 构建产物（原占用约 \(Format.bytes(cargoBytes))）。") }
            if trashed > 0 { status.append("\(trashed) 项已移到废纸篓。清空废纸篓后释放空间。") }
            if !locked.isEmpty { status.append("正在构建，已跳过：\(locked.joined(separator: "、"))") }
            if !failed.isEmpty { status.append("清理失败：\(failed.joined(separator: "、"))") }
            if status.isEmpty { status.append("没有可清理的增量缓存。") }
            message = status.joined(separator: "\n")
            busy.removeAll()
            refreshFree()
        }
    }

    /// Updates the list after a successful move and returns the original size.
    private func apply(_ mode: CleanMode, to target: DiskItem) -> Int64 {
        guard let i = targets.firstIndex(where: { $0.id == target.id }) else { return 0 }
        switch mode {
        case .full:
            targets.remove(at: i)
            return target.sizeBytes ?? 0
        case .incremental:
            let freed = target.incrementalBytes ?? 0
            targets[i].incrementalBytes = 0
            targets[i].sizeBytes = target.sizeBytes.map { max(0, $0 - freed) }
            return freed
        }
    }

    // MARK: Low-space notification

    private func checkFreeSpace() {
        refreshFree()
        guard isLow, Bundle.main.bundleIdentifier != nil,
              Date().timeIntervalSince(lastNotified ?? .distantPast) > 6 * 3600 else { return }
        lastNotified = Date()
        let content = UNMutableNotificationContent()
        content.title = "磁盘空间不足"
        content.body = "只剩 \(Format.bytes(freeBytes ?? 0))。打开 Derust 查看磁盘占用。"
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
    }
}

enum Format {
    static func bytes(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false  // "0 KB", not "Zero KB".
        return f.string(fromByteCount: n)
    }

    static func age(_ date: Date) -> String {
        guard date > .distantPast else { return "未知" }
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}
