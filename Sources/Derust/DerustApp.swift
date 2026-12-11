import AppKit
import DerustCore
import ServiceManagement
import SwiftUI

@main
struct DerustApp: App {
    @NSApplicationDelegateAdaptor private var delegate: DerustDelegate

    var body: some Scene {
        let store = delegate.store
        MenuBarExtra {
            ContentView().environment(store)
        } label: {
            Image(systemName: store.isLow ? "externaldrive.fill.badge.exclamationmark" : "externaldrive")
                .accessibilityLabel("Derust")
            if let free = store.freeBytes { Text(Format.bytes(free)) }
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class DerustDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    private var window: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Snapshot.run(store: store, to: URL(fileURLWithPath: args[i + 1]))
        } else if args.contains("--models") {
            showWindow(category: .models)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow(category: .all)
        return false
    }

    private func showWindow(category: Category) {
        if window == nil {
            let view = NSHostingView(rootView: ContentView(category: category).environment(store))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Derust"
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct ContentView: View {
    @Environment(Store.self) private var store
    private struct PendingDelete {
        let ids: Set<DiskItem.ID>
        var isStale = false
    }
    @State private var pending: PendingDelete?
    @State private var category: Category
    @State private var selection = Set<DiskItem.ID>()
    @State private var showSettings = false

    init(category: Category = .all) {
        _category = State(initialValue: category)
    }

    private var visibleTargets: [DiskItem] {
        store.targets.filter { category == .all || $0.kind.category == category }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            if showSettings {
                SettingsView()
            } else {
                Picker("类别", selection: $category) {
                    ForEach(Category.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(pending != nil)
                .onChange(of: category) { _, _ in selection.removeAll() }
                list
            }
            Divider()
            footer
        }
        .padding(12)
        // A fixed size: the menu bar panel draws and hit-tests wrongly after it resizes.
        .frame(width: 560, height: 560)
        .onAppear {
            store.refreshFree()
            if store.targets.isEmpty { store.scan() }
        }
        .onChange(of: store.targets.map(\.id)) { _, ids in selection.formIntersection(ids) }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("可用空间 \(store.freeBytes.map(Format.bytes) ?? "—")")
                    .font(.headline)
                    .foregroundStyle(store.isLow ? .red : .primary)
                Text(summary).font(.caption).foregroundStyle(.secondary)
                    .help("占用按项目统计。共享文件可能被重复计入。")
            }
            Spacer()
            if store.isWorking { ProgressView().controlSize(.small) }
            Button { store.scan() } label: { Image(systemName: "arrow.clockwise") }
                .help("重新扫描").disabled(store.isWorking || pending != nil)
            Button { showSettings.toggle() } label: { Image(systemName: showSettings ? "list.bullet" : "gearshape") }
                .help(showSettings ? "返回列表" : "设置").disabled(pending != nil)
        }
    }

    private var summary: String {
        let items = visibleTargets
        if store.isScanning && items.isEmpty { return "正在扫描…" }
        let bytes = items.compactMap(\.sizeBytes).reduce(0, +)
        var text = "\(items.count) 项，占用 \(Format.bytes(bytes))"
        if store.isMeasuring { text += "（统计中）" }
        return text
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(visibleTargets) { target in
                    TargetRow(target: target, staleDays: store.staleDays,
                              selected: selection.contains(target.id),
                              busy: store.busy.contains(target.id)) {
                        guard pending == nil, !store.isWorking else { return }
                        if selection.contains(target.id) {
                            selection.remove(target.id)
                        } else {
                            selection.insert(target.id)
                        }
                    }
                    Divider()
                }
            }
        }
        .frame(maxHeight: .infinity)
        .overlay {
            if visibleTargets.isEmpty && !store.isScanning {
                Text("没有找到匹配的项目").foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = store.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            if let pending { confirmBar(pending) } else if !showSettings { actionButtons }
        }
    }

    private func confirmBar(_ pending: PendingDelete) -> some View {
        let items = store.targets.filter { pending.ids.contains($0.id) }
        let cargoCount = items.filter { $0.kind == .cargo }.count
        let trashCount = items.count - cargoCount
        let bytes = items.compactMap(\.sizeBytes).reduce(0, +)
        let title = pending.isStale
            ? "清理 \(cargoCount) 个过期 Cargo target（\(Format.bytes(bytes))）？"
            : "清理所选的 \(items.count) 项（\(Format.bytes(bytes))）？"
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                if cargoCount > 0 {
                    Text("永久删除 \(cargoCount) 个 Cargo target。下次构建会重新编译。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if trashCount > 0 {
                    Text("将 \(trashCount) 项移到废纸篓。清空废纸篓后释放空间。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if items.contains(where: { $0.kind.isSharedStore }) {
                    Text("包含 Hugging Face 共享存储。删除后，依赖它的 HF 模型将无法加载。")
                        .font(.caption).fontWeight(.medium).foregroundStyle(.red)
                }
                if items.contains(where: { $0.kind.category == .python || $0.kind.category == .node }) {
                    Text("请先停止使用所选目录的程序。依赖可能需要重装。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("取消") { self.pending = nil }
                .keyboardShortcut(.cancelAction)
            Button(cargoCount == 0 ? "移到废纸篓" : "确认清理", role: .destructive) {
                store.clean(pending.ids, mode: .full)
                selection.subtract(pending.ids)
                self.pending = nil
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(items.isEmpty || store.isWorking)
        }
        .padding(8)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var actionButtons: some View {
        let selectable = visibleTargets
        let selected = selection.intersection(selectable.map(\.id))
        let selectedCargo = selected.intersection(selectable.filter { $0.kind == .cargo }.map(\.id))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("全选") { selection = Set(selectable.map(\.id)) }
                    .disabled(selectable.isEmpty || store.isWorking)
                Button("取消") { selection.removeAll() }
                    .disabled(selection.isEmpty)
                Spacer()
                if category == .all || category == .cargo {
                    Button("清理 Rust 增量缓存") {
                        store.clean(selectedCargo, mode: .incremental)
                        selection.subtract(selectedCargo)
                    }
                    .disabled(selectedCargo.isEmpty || store.isWorking)
                    .help("只清理所选 Cargo target 的 incremental 目录")
                }
                Button("清理所选") { pending = PendingDelete(ids: selected) }
                    .disabled(selected.isEmpty || store.isWorking)
            }
            HStack {
                if category == .all || category == .cargo {
                    Button("清理过期 Cargo target（\(store.staleTargets.count) 个，\(Format.bytes(store.staleBytes))）") {
                        pending = PendingDelete(ids: Set(store.staleTargets.map(\.id)), isStale: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.staleTargets.isEmpty || store.isWorking)
                }
                Spacer()
                Button("退出") { NSApplication.shared.terminate(nil) }
            }
        }
    }
}

enum Category: String, CaseIterable {
    case all = "全部"
    case cargo = "Rust"
    case models = "模型"
    case python = "Python"
    case node = "Node.js"
}

private extension DiskItemKind {
    var category: Category {
        switch self {
        case .cargo: .cargo
        case .modelWeights, .modelStore: .models
        case .pythonEnvironment, .pythonCache, .uvCache: .python
        case .nodeDependencies, .nodeCache: .node
        }
    }
}

struct TargetRow: View {
    let target: DiskItem
    let staleDays: Int
    let selected: Bool
    let busy: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: selected ? "checkmark.square.fill" : "square")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).fontWeight(.medium).lineLimit(1)
                    if target.kind != .cargo { Badge(text: target.kind.category.rawValue, color: .gray) }
                    if target.kind == .cargo || target.source != .mainRepo {
                        Badge(text: sourceLabel, color: sourceColor)
                    }
                    if target.isOrphanWorktree { Badge(text: "已失效", color: .red) }
                    else if target.isStale(days: staleDays) { Badge(text: "过期", color: .orange) }
                }
                Text(displayPath).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if case .modelStore(_, let names) = target.kind {
                    ForEach(names, id: \.self) { name in
                        Text(name).font(.caption).lineLimit(1).truncationMode(.middle).help(name)
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if busy { ProgressView().controlSize(.small) }
                else { Text(target.sizeBytes.map(Format.bytes) ?? "…").monospacedDigit() }
                Text(activity)
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        .contextMenu {
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([target.path]) }
        }
    }

    private var activity: String {
        let age = Format.age(target.lastModified)
        if target.kind == .cargo {
            return "增量 \(target.incrementalBytes.map(Format.bytes) ?? "…") · \(age)"
        }
        return "修改于 \(age)"
    }

    /// Project name, plus the worktree name for worktrees.
    private var title: String {
        switch target.kind {
        case .cargo: break
        case .modelStore(let name, _): return name
        case .uvCache: return "uv 缓存"
        case .pythonCache(let tool), .nodeCache(let tool): return tool + " 缓存"
        case .pythonEnvironment, .nodeDependencies:
            return "\(target.projectPath.lastPathComponent) / \(target.path.lastPathComponent)"
        case .modelWeights: return target.path.lastPathComponent
        }
        // Name a target dir set by CARGO_TARGET_DIR, so it differs from `target` in the same project.
        let dir = target.path.lastPathComponent
        return dir == "target" ? projectName : "\(projectName) · \(dir)"
    }

    private var projectName: String {
        let parts = target.projectPath.pathComponents
        switch target.source {
        case .claudeWorktree:
            if let i = parts.lastIndex(of: ".claude"), i > 0, i + 2 < parts.count {
                return "\(parts[i - 1]) / \(parts[i + 2])"
            }
        case .codexWorktree:
            if let i = parts.lastIndex(of: "worktrees"), i + 2 < parts.count {
                return parts[(i + 2)...].joined(separator: " / ")
            }
        case .mainRepo: break
        }
        return target.projectPath.lastPathComponent
    }

    private var displayPath: String {
        let path = target.kind == .cargo ? target.projectPath.path : target.path.path
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private var sourceLabel: String {
        switch target.source {
        case .claudeWorktree: "Claude"
        case .codexWorktree: "Codex"
        case .mainRepo: "主仓库"
        }
    }

    private var sourceColor: Color {
        switch target.source {
        case .claudeWorktree: .orange
        case .codexWorktree: .blue
        case .mainRepo: .gray
        }
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

struct SettingsView: View {
    @Environment(Store.self) private var store
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        @Bindable var store = store
        Form {
            Section("扫描目录（每行一个）") {
                TextEditor(text: Binding(
                    get: { store.roots.joined(separator: "\n") },
                    set: { store.roots = $0.split(separator: "\n").map(String.init) }))
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 80)
                Text("应用还会检查 Hugging Face、Ollama 及常见的 Python 和 Node.js 包缓存目录。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Stepper("可用空间低于 \(store.thresholdGB) GB 时通知", value: $store.thresholdGB, in: 5...500, step: 5)
                Stepper("Cargo target 超过 \(store.staleDays) 天未构建算过期", value: $store.staleDays, in: 1...90)
                Toggle("登录时启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            store.message = "无法修改登录项：\(error.localizedDescription)"
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
        }
        .formStyle(.grouped)
        .frame(maxHeight: .infinity)
    }
}
