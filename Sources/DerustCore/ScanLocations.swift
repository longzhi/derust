import Foundation

extension Scanner {
    static func knownLocations(home: URL, environment: [String: String]) -> [String: DiskItemKind] {
        func configuredPath(_ key: String) -> URL? {
            guard let path = environment[key], path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        let cache = configuredPath("XDG_CACHE_HOME") ?? home.appendingPathComponent(".cache")
        let hfHome = configuredPath("HF_HOME") ?? cache.appendingPathComponent("huggingface")
        let hfHub = configuredPath("HF_HUB_CACHE") ?? hfHome.appendingPathComponent("hub")
        let ollama = configuredPath("OLLAMA_MODELS") ?? home.appendingPathComponent(".ollama/models")
        let locations: [(String, DiskItemKind)] = [
            ("Library/Caches/pip", .pythonCache("pip")),
            (".npm/_cacache", .nodeCache("npm")),
            ("Library/pnpm/store", .nodeCache("pnpm")),
            (".yarn/berry/cache", .nodeCache("Yarn")),
            ("Library/Caches/Yarn", .nodeCache("Yarn")),
            (".bun/install/cache", .nodeCache("Bun")),
        ]
        var known: [String: DiskItemKind] = [:]
        for (path, kind) in locations {
            known[home.appendingPathComponent(path).path] = kind
        }
        known[cache.appendingPathComponent("pip").path] = .pythonCache("pip")
        let uv = configuredPath("UV_CACHE_DIR") ?? cache.appendingPathComponent("uv")
        if hasFile("CACHEDIR.TAG", in: uv) {
            known[uv.path] = .uvCache
        }

        // Count Ollama as one store because multiple models can share blobs.
        if hasEntry("blobs", in: ollama), hasEntry("manifests", in: ollama),
           let store = canonicalURL(ollama) {
            known[ollama.path] = .modelStore("Ollama", modelNames: ollamaModelNames(in: store))
        }
        let hfRepos = (try? FileManager.default.contentsOfDirectory(at: hfHub, includingPropertiesForKeys: nil)) ?? []
        for repo in hfRepos where repo.lastPathComponent.hasPrefix("models--") {
            let model = String(repo.lastPathComponent.dropFirst("models--".count))
            known[repo.path] = .modelStore("Hugging Face · " + model.replacingOccurrences(of: "--", with: "/"))
        }
        let shared = hfHub.appendingPathComponent("blobs")
        if hasEntry(".huggingface-shared-blobs", in: shared) {
            known[shared.path] = .modelStore(DiskItemKind.sharedHuggingFaceStore)
        }
        var existing: [String: DiskItemKind] = [:]
        for (path, kind) in known {
            let url = URL(fileURLWithPath: path)
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink == false,
                  let canonical = canonicalURL(url) else { continue }
            existing[canonical.path] = kind
        }
        return existing
    }

    private static func ollamaModelNames(in store: URL) -> [String] {
        let manifests = store.appendingPathComponent("manifests", isDirectory: true)
        guard let files = FileManager.default.enumerator(
            at: manifests, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let rootDepth = manifests.pathComponents.count
        var names: [String] = []
        for case let file as URL in files {
            let parts = Array(file.pathComponents.dropFirst(rootDepth))
            guard parts.count == 4,
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let registry = parts[0] == "registry.ollama.ai" ? "" : parts[0] + "/"
            let namespace = parts[1] == "library" && registry.isEmpty ? "" : parts[1] + "/"
            names.append("\(registry)\(namespace)\(parts[2]):\(parts[3])")
        }
        return names.sorted()
    }
}
