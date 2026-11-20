import DerustCore
import Foundation
import Observation
import UserNotifications

@Observable @MainActor
final class Store {
    var targets: [TargetDir] = []
    var selection = Set<TargetDir.ID>()
    var isScanning = false
    var isMeasuring = false
    var freeBytes: Int64?
    /// IDs of targets that are being cleaned right now.
    var busy = Set<TargetDir.ID>()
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
    var totalBytes: Int64 { targets.compactMap(\.sizeBytes).reduce(0, +) }
    var staleTargets: [TargetDir] { targets.filter { $0.isStale(days: staleDays) } }
    var staleBytes: Int64 { staleTargets.compactMap(\.sizeBytes).reduce(0, +) }
    var selectedBytes: Int64 {
        targets.filter { selection.contains($0.id) }.compactMap(\.sizeBytes).reduce(0, +)
    }

    // MARK: Actions

    func refreshFree() { freeBytes = Disk.availableBytes() }

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        message = nil
        let roots = self.roots.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        Task {
            let result = await Task.detached { Scanner.scan(roots: roots) }.value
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
            selection.formIntersection(targets.map(\.id))
            isScanning = false
            await measure(result.targets)
        }
    }

    private func measure(_ list: [TargetDir]) async {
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

    func clean(_ ids: Set<TargetDir.ID>, mode: CleanMode) {
        let chosen = targets.filter { ids.contains($0.id) && !busy.contains($0.id) }
        guard !chosen.isEmpty else { return }
        busy.formUnion(chosen.map(\.id))
        message = nil
        Task {
            var locked: [String] = []
            var trash: [URL] = []
            var reclaimed: Int64 = 0
            for target in chosen {
                do {
                    let path = target.path
                    trash += try await Task.detached { try Cleaner.moveAside(path, mode: mode) }.value
                    reclaimed += apply(mode, to: target)
                } catch CleanError.locked {
                    locked.append(target.projectPath.lastPathComponent)
                } catch {
                    locked.append("\(target.projectPath.lastPathComponent)（\(error.localizedDescription)）")
                }
                busy.remove(target.id)
            }
            selection.subtract(chosen.map(\.id))
            var text = "已释放约 \(Format.bytes(reclaimed))，后台删除中…"
            if !locked.isEmpty { text += "\n跳过（正在构建）：\(locked.joined(separator: "、"))" }
            message = text
            await Task.detached(priority: .utility) { Cleaner.purge(trash) }.value
            refreshFree()
            if message == text { message = text.replacingOccurrences(of: "，后台删除中…", with: "。") }
        }
    }

    /// Updates the list after a successful move. Returns the bytes freed.
    private func apply(_ mode: CleanMode, to target: TargetDir) -> Int64 {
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

    func cleanStale() { clean(Set(staleTargets.map(\.id)), mode: .full) }

    // MARK: Low-space notification

    private func checkFreeSpace() {
        refreshFree()
        guard isLow, Bundle.main.bundleIdentifier != nil,
              Date().timeIntervalSince(lastNotified ?? .distantPast) > 6 * 3600 else { return }
        lastNotified = Date()
        let content = UNMutableNotificationContent()
        content.title = "磁盘空间不足"
        content.body = "只剩 \(Format.bytes(freeBytes ?? 0))。点菜单栏的 Derust 图标，清理 Rust 构建产物。"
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
