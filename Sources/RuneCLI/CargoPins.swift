import Foundation

enum CargoPins {
    static let dependencies = ["dependencies", "dev-dependencies", "build-dependencies"]

    struct Entry {
        let table: String
        let key: String
        let spec: ProjectTOML.Value

        var package: String { spec["package"]?.string ?? key }
        var git: String? { spec["git"]?.string.map(CargoPins.normalize) }
        var rev: String? { spec["rev"]?.string }
        var isPath: Bool { spec["path"]?.string != nil }
        var isRune: Bool { package == "rune" || package.hasPrefix("rune-") || package.hasPrefix("rune_") }
        var patch: Bool { table == "patch.crates-io" }
        var upstream: Bool { git.map { GitRepository.upstream($0, .cargo) } ?? false }
    }

    private struct Pin: Hashable {
        var source: String
        var revision: String?
    }

    /// Cargo distinguishes Git transports. Treat a trailing slash and .git
    /// suffix as equivalent but keep the transport when detecting split pins.
    static func normalize(_ url: String) -> String {
        var clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.last == "/" { clean.removeLast() }
        if clean.hasSuffix(".git") { clean.removeLast(4) }
        return clean
    }

    /// Visit aliases, platform tables, workspace members, and patches in
    /// manifest order. The rewriter uses the exact same dependency list.
    static func entries(_ document: ProjectTOML, member: ProjectTOML? = nil) -> [Entry] {
        var result = [Entry]()
        func append(_ name: String, _ node: ProjectTOML.Value?) {
            guard let node, node.isTable else { return }
            for key in node.keys {
                guard let spec = node[key], spec.isTable else { continue }
                let entry = Entry(table: name, key: key, spec: spec)
                if entry.git != nil || entry.isPath { result.append(entry) }
            }
        }
        let root = document.root
        for name in dependencies {
            append(name, root[name] ?? (name == "dependencies" ? member?.root[name] : nil))
        }
        append("workspace.dependencies", root["workspace"]?["dependencies"])
        if let targets = root["target"] {
            for target in targets.keys {
                for name in dependencies { append("target.\(target).\(name)", targets[target]?[name]) }
            }
        }
        if let patches = root["patch"] {
            for source in patches.keys { append("patch.\(source)", patches[source]) }
        }
        return result
    }

    static func check(_ manifest: ProjectTOML, required: [String],
                      member: ProjectTOML? = nil, lock: ProjectTOML? = nil, pin: RunePin? = nil,
                      wasmBindgenCLI: String? = nil) -> [String] {
        let wanted = Set(required)
        let all = entries(manifest, member: member)
        let urls = Set(all.filter(\.isRune).compactMap(\.git))
        let git = all.filter { entry in
            guard let url = entry.git else { return false }
            return entry.isRune || urls.contains(url) || (entry.patch && wanted.contains(entry.package))
        }
        func missing(_ patches: Set<String>) -> [String] {
            wanted.subtracting(patches).sorted().map { "patch.crates-io.\($0): missing; Rune patches it at this rev" }
        }
        if git.isEmpty {
            guard all.contains(where: { $0.isPath && $0.isRune }) else {
                return ["no Rune dependency found in the manifest"]
            }
            return missing(Set(all.filter(\.patch).map(\.package)))
        }
        var problems = [String]()
        for entry in git where entry.rev == nil {
            problems.append("\(entry.table).\(entry.package): no `rev`; pin a `dev` rev")
        }
        let sources = Set(git.map { Pin(source: $0.git ?? "", revision: $0.rev) })
        if sources.count > 1 {
            problems.append("Rune git lines differ; use one `git` URL and one `rev` on all of them:")
            for entry in git {
                problems.append("  \(entry.table).\(entry.package): git = \(entry.git ?? "<none>") rev = \(entry.rev ?? "<none>")")
            }
        }
        let allURLs = Set(sources.map(\.source))
        var patches = Set(git.filter(\.patch).map(\.package))
        for entry in all where entry.patch && allURLs.contains(entry.git ?? "") { patches.insert(entry.key) }
        problems += missing(patches)
        for name in patches.subtracting(wanted).sorted() {
            problems.append("patch.crates-io.\(name): Rune no longer patches it at this rev; remove it")
        }
        if let lock {
            problems += checkLock(lock, urls: allURLs, revisions: Set(sources.compactMap(\.revision)),
                                  required: wanted, wasmBindgenCLI: wasmBindgenCLI)
        }
        if let pin { problems += pin.issues(for: Set(all.filter(\.upstream).compactMap(\.rev))) }
        return problems
    }

    private static func compatible(_ a: String, _ b: String) -> Bool {
        func key(_ value: String) -> SIMD3<UInt64>? {
            let core = value.prefix { $0 != "+" && $0 != "-" }.split(separator: ".", omittingEmptySubsequences: false)
            guard let first = core.first, let major = UInt64(first) else { return nil }
            let minor = core.dropFirst().first.flatMap { UInt64($0) } ?? 0
            let patch = core.dropFirst(2).first.flatMap { UInt64($0) } ?? 0
            if major > 0 { return SIMD3(major, 0, 0) }
            if minor > 0 { return SIMD3(0, minor, 0) }
            return SIMD3(0, 0, patch)
        }
        guard let lhs = key(a), let rhs = key(b) else { return true }
        return lhs == rhs
    }

    private static func checkLock(_ document: ProjectTOML, urls: Set<String>, revisions: Set<String>,
                                  required: Set<String>, wasmBindgenCLI: String?) -> [String] {
        var problems = [String]()
        var commits = [String: [String]](), wasm = Set<String>()
        var registry = [String: [String]](), patched = [String: [String]]()
        for package in document.root["package"]?.items ?? [] {
            let name = package["name"]?.string ?? ""
            let version = package["version"]?.string
            if name == "wasm-bindgen", let version { wasm.insert(version) }
            let source = package["source"]?.string ?? ""
            if !name.isEmpty, required.contains(name) {
                let published = source.hasPrefix("registry+https://github.com/rust-lang/crates.io-index")
                    || source.hasPrefix("sparse+https://index.crates.io")
                if published { registry[name, default: []].append(version ?? "") }
                else { patched[name, default: []].append(version ?? "") }
            }
            if source.hasPrefix("git+"), let hash = source.firstIndex(of: "#") {
                let url = normalize(String(source[..<hash].dropFirst(4).prefix { $0 != "?" }))
                if urls.contains(url) {
                    let sha = String(source[source.index(after: hash)...])
                    commits[sha, default: []].append(name)
                }
            }
        }
        for name in registry.keys.sorted() {
            let leaks = (registry[name] ?? []).filter { version in
                patched[name]?.contains { compatible(version, $0) } ?? true
            }
            if !leaks.isEmpty {
                problems.append("Cargo.lock: \(name) \(leaks.joined(separator: ", ")) resolves from crates.io, not its [patch.crates-io] entry; check that entry's git URL and rev, then run `rune pins sync`")
            }
        }
        if commits.isEmpty {
            problems.append("Cargo.lock: no package from the Rune git URL; run `cargo update -p rune`")
        } else if commits.count > 1 {
            problems.append("Cargo.lock: Rune's crates resolve to more than one commit (two copies of Rune):")
            for hash in commits.keys.sorted() {
                problems.append("  \(hash): \((commits[hash] ?? []).sorted().joined(separator: ", "))")
            }
        }
        if !revisions.isEmpty {
            for hash in commits.keys.sorted() where !revisions.contains(where: { RunePin.matches($0, commit: hash) }) {
                problems.append("Cargo.lock: Rune is locked at \(hash), not the manifest's rev; run `cargo update -p rune`")
            }
        }
        if let expected = wasmBindgenCLI {
            if wasm.isEmpty {
                problems.append("Cargo.lock: no wasm-bindgen package to compare with --wasm-bindgen-cli")
            } else if wasm != [expected] {
                problems.append("wasm-bindgen: Cargo.lock has \(wasm.sorted().joined(separator: ", ")), the CLI pin is \(expected); make them match")
            }
        }
        return problems
    }
}
