import AppKit
import DerustCore
import ServiceManagement
import SwiftUI

@main
struct DerustApp: App {
    @State private var store = Store()

    init() {
        // No Dock icon, also when started with `swift run`.
        NSApplication.shared.setActivationPolicy(.accessory)
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Snapshot.run(store: store, to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
    }

    var body: some Scene {
        MenuBarExtra {
            ContentView().environment(store)
        } label: {
            Image(systemName: store.isLow ? "externaldrive.fill.badge.exclamationmark" : "externaldrive")
            if let free = store.freeBytes { Text(Format.bytes(free)) }
        }
        .menuBarExtraStyle(.window)
    }
}

struct ContentView: View {
    @Environment(Store.self) private var store
    /// A delete that waits for confirmation. The panel cannot show system
    /// dialogs: they take focus, the panel closes, and the action never runs.
    enum PendingDelete { case selected, stale }
    @State var pending: PendingDelete?
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            if showSettings { SettingsView() } else { list }
            Divider()
            footer
        }
        .padding(12)
        .frame(width: 560)
        .onAppear {
            store.refreshFree()
            if store.targets.isEmpty { store.scan() }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("可用空间 \(store.freeBytes.map(Format.bytes) ?? "—")")
                    .font(.headline)
                    .foregroundStyle(store.isLow ? .red : .primary)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if store.isScanning || store.isMeasuring { ProgressView().controlSize(.small) }
            Button { store.scan() } label: { Image(systemName: "arrow.clockwise") }
                .help("重新扫描").disabled(store.isScanning)
            Button { showSettings.toggle() } label: { Image(systemName: showSettings ? "list.bullet" : "gearshape") }
                .help(showSettings ? "返回列表" : "设置")
        }
    }

    private var summary: String {
        if store.isScanning && store.targets.isEmpty { return "正在扫描…" }
        var text = "\(store.targets.count) 个 target 目录，共 \(Format.bytes(store.totalBytes))"
        if store.isMeasuring { text += "（统计中）" }
        return text
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(store.targets) { target in
                    TargetRow(target: target, staleDays: store.staleDays,
                              selected: store.selection.contains(target.id),
                              busy: store.busy.contains(target.id)) {
                        if store.selection.contains(target.id) {
                            store.selection.remove(target.id)
                        } else {
                            store.selection.insert(target.id)
                        }
                    }
                    Divider()
                }
            }
        }
        .frame(height: 380)
        .overlay {
            if store.targets.isEmpty && !store.isScanning {
                Text("没有找到 Cargo target 目录").foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = store.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            if let pending { confirmBar(pending) } else { actionButtons }
        }
    }

    private func confirmBar(_ kind: PendingDelete) -> some View {
        let title = switch kind {
        case .selected: "删除 \(store.selection.count) 个 target 目录（\(Format.bytes(store.selectedBytes))）？"
        case .stale: "删除 \(store.staleTargets.count) 个 \(store.staleDays) 天未动的 target 目录（\(Format.bytes(store.staleBytes))）？"
        }
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text("下次构建要完整重新编译。").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") { pending = nil }
                .keyboardShortcut(.cancelAction)
            Button("删除", role: .destructive) {
                switch kind {
                case .selected: store.clean(store.selection, mode: .full)
                case .stale: store.cleanStale()
                }
                pending = nil
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(8)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var actionButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("全选") { store.selection = Set(store.targets.map(\.id)) }
                Button("取消") { store.selection.removeAll() }
                    .disabled(store.selection.isEmpty)
                Spacer()
                Button("清理增量缓存") { store.clean(store.selection, mode: .incremental) }
                    .disabled(store.selection.isEmpty)
                    .help("只删除 incremental 目录，依赖不用重新编译")
                Button("删除 target") { pending = .selected }
                    .disabled(store.selection.isEmpty)
            }
            HStack {
                Button("清理 \(store.staleDays) 天未动的全部（\(store.staleTargets.count) 个，\(Format.bytes(store.staleBytes))）") {
                    pending = .stale
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.staleTargets.isEmpty)
                Spacer()
                Button("退出") { NSApplication.shared.terminate(nil) }
            }
        }
    }
}

struct TargetRow: View {
    let target: TargetDir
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
                    Badge(text: sourceLabel, color: sourceColor)
                    if target.isOrphanWorktree { Badge(text: "已失效", color: .red) }
                    else if target.isStale(days: staleDays) { Badge(text: "过期", color: .orange) }
                }
                Text(displayPath).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if busy { ProgressView().controlSize(.small) }
                else { Text(target.sizeBytes.map(Format.bytes) ?? "…").monospacedDigit() }
                Text("增量 \(target.incrementalBytes.map(Format.bytes) ?? "…") · \(Format.age(target.lastModified))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .contextMenu {
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([target.path]) }
        }
    }

    /// Project name, plus the worktree name for worktrees.
    private var title: String {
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
        (target.projectPath.path as NSString).abbreviatingWithTildeInPath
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
            }
            Section {
                Stepper("可用空间低于 \(store.thresholdGB) GB 时通知", value: $store.thresholdGB, in: 5...500, step: 5)
                Stepper("超过 \(store.staleDays) 天未构建算过期", value: $store.staleDays, in: 1...90)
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
        .frame(height: 380)
    }
}
