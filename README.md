# Derust

Derust is a macOS menu bar app. It shows disk space used by Rust builds, local ML models, and Python and Node.js packages.

Each git worktree has its own `target` directory. If you use AI coding tools such as Claude Code and Codex, which make a worktree for each task, these directories can use hundreds of gigabytes.

## Features

- Scans `~/workspace`, `~/.codex/worktrees`, and `~/Models` by default. Add other folders or external drives in Settings.
- Shows the disk space for each item. Shared files can count toward more than one item.
- Finds Cargo `target` directories and shows whether they belong to a Claude worktree, a Codex worktree, or the main repository. You can remove incremental caches or full targets. Bulk cleanup applies to stale Cargo targets only. Derust skips targets when Cargo holds a build lock.
- Finds model weights such as SafeTensors, GGUF, ONNX, TFLite, PyTorch checkpoints, and Core ML packages. Shows the space used by Hugging Face and Ollama stores and lists the Ollama model names.
- Finds Python virtual environments with `pyvenv.cfg` and common pip and uv caches.
- Finds `node_modules` folders in Node.js projects and common npm, pnpm, Yarn, and Bun caches.
- Moves selected model files, model stores, Python environments, caches, and package directories to the macOS Trash after confirmation. Empty the Trash to reclaim their disk space. The confirmation warns you when the selection includes the shared Hugging Face blob store, because the models that link to it stop loading.
- Checks free disk space every 30 minutes. Sends a notification when free space is below a threshold (maximum one notification in 6 hours).

## Requirements

- macOS 14 or later
- Swift 6 toolchain (Xcode or Command Line Tools)

## Build and install

```bash
./scripts/bundle.sh            # Builds build/Derust.app
./scripts/bundle.sh --install  # Installs the app in /Applications and starts it
```

Open Derust again in Finder while it is running to show its window. To start Derust with the Models view open, run `open build/Derust.app --args --models` when the app is closed.

## Development

```bash
swift test                                                     # Runs the core library tests
swift build && .build/debug/Derust --snapshot /tmp/panel.png   # Scans, then renders the panel to a PNG file
```

Code structure:

- `Sources/DerustCore` handles scanning, disk usage, and cleanup.
- `Sources/Derust`: the SwiftUI `MenuBarExtra` UI and app state (`Store`).
- `Resources/AppIcon.icns`: the app icon. `scripts/make-icon.swift` draws it.

## License

[MIT](LICENSE)
