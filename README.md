# Derust

Derust is a macOS menu bar app. It finds the `target` directories of Rust (Cargo) projects and removes them to free disk space.

Each git worktree has its own `target` directory. If you use AI coding tools such as Claude Code and Codex, which make a worktree for each task, these directories can use hundreds of gigabytes.

## Features

- Scans `~/workspace` and `~/.codex/worktrees`. You can change these folders in Settings.
- Finds Cargo `target` directories by their `CACHEDIR.TAG` file.
- Shows the source of each directory: Claude worktree (`<project>/.claude/worktrees/`), Codex worktree, or main repository.
- Marks a directory as **stale** if no build occurred in it for N days. Marks it as **orphan** if git no longer knows its worktree.
- Gives two cleanup modes:
  - **Clean incremental cache**: removes only the `incremental` directories. Dependencies do not compile again.
  - **Delete target**: removes the full directory. This has the same effect as `cargo clean`.
- Removes all stale directories with one click.
- Skips directories where a build is running. Cargo holds a `flock` on `.cargo-lock` during a build, and Derust checks for this lock.
- Renames a directory first, which is instant, and then deletes it in the background. If the app stops during a deletion, the next scan completes it.
- Checks free disk space every 30 minutes. Sends a notification when free space is below a threshold (maximum one notification in 6 hours).

## Requirements

- macOS 14 or later
- Swift 6 toolchain (Xcode or Command Line Tools)

## Build and install

```bash
./scripts/bundle.sh            # Builds build/Derust.app
./scripts/bundle.sh --install  # Copies the app to /Applications and starts it
```

## Development

```bash
swift test                                                     # Runs the core library tests
swift build && .build/debug/Derust --snapshot /tmp/panel.png   # Scans, then renders the panel to a PNG file
```

Code structure:

- `Sources/DerustCore`: scan (`Scanner`), disk usage (`Sizer`, which uses `du`), and cleanup (`Cleaner`). No UI dependencies.
- `Sources/Derust`: the SwiftUI `MenuBarExtra` UI and app state (`Store`).
- `Resources/AppIcon.icns`: the app icon. `scripts/make-icon.swift` draws it.

## License

[MIT](LICENSE)
