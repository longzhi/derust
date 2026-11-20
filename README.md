# Derust

macOS 菜单栏工具，扫描并清理 Rust（Cargo）项目的 `target` 目录。

## 功能

- 扫描 `~/workspace` 和 `~/.codex/worktrees`（可在设置里改），识别含 `CACHEDIR.TAG` 的 Cargo `target` 目录。
- 标出来源：Claude worktree（`<项目>/.claude/worktrees/`）、Codex worktree、主仓库。
- 标出"过期"（N 天未构建）和"已失效"（git 已不再记录这个 worktree）。
- 两种清理方式：
  - **清理增量缓存**：只删除 `incremental` 目录，依赖不用重新编译。
  - **删除 target**：效果等同 `cargo clean`。
- 一键清理全部过期目录。
- 正在构建的目录（cargo 持有 `.cargo-lock` 的 flock）会跳过。
- 清理先把目录改名（立即完成），再在后台删除。中途退出时，下次扫描会删除遗留目录。
- 每 30 分钟检查可用空间，低于阈值时发系统通知（每 6 小时最多一次）。

## 构建和安装

```bash
./scripts/bundle.sh            # 生成 build/Derust.app
./scripts/bundle.sh --install  # 复制到 /Applications 并启动
```

## 开发

```bash
swift test                                   # 运行核心库测试
swift build && .build/debug/Derust --snapshot /tmp/panel.png   # 扫描后把面板渲染成 PNG
```

代码结构：

- `Sources/DerustCore`：扫描（`Scanner`）、统计大小（`Sizer`，调用 `du`）、清理（`Cleaner`）。没有 UI 依赖。
- `Sources/Derust`：SwiftUI `MenuBarExtra` 界面和状态（`Store`）。

## 许可证

[MIT](LICENSE)
