/// Shared by status and commit diffs. A directory identifies the owner of a new
/// module, while only an explicit mapping establishes its source coverage.
struct ParityIndex {
    struct Match {
        var target: String?
        var files: [String]
        var tests: String?
        var mapped: Bool
    }

    private var modules: [String: ModuleMapping] = [:]
    private var roots: [String: Match] = [:]
    private var explicitSources: Set<String> = []
    private(set) var swiftPaths: Set<String> = []

    init(_ map: UpstreamMap) {
        for crate in map.crates {
            addRoot(crate.upstreamPath, crate.swiftTarget, crate.swiftPath, crate.testTarget, crate.status)
            addModules(crate.moduleMappings, under: crate.upstreamPath, version: map.version)
            swiftPaths.formUnion(crate.swiftOnly ?? [])
        }
        for theme in map.themes ?? [] {
            addRoot(theme.upstreamPath, theme.swiftTarget, theme.swiftPath, theme.testTarget, theme.status)
            addModules(theme.moduleMappings, under: theme.upstreamPath, version: map.version)
            swiftPaths.formUnion(theme.swiftOnly ?? [])
        }
        for example in map.examples {
            addRoot(example.upstreamPath, example.swiftTarget, example.swiftPath, nil, nil)
        }
        for bin in (map.crateExamples ?? []) + (map.extraBins ?? []) {
            addRoot(bin.upstreamPath, bin.swiftTarget, bin.swiftPath, bin.testTarget, bin.status)
        }
        for module in map.extraMappings ?? [] {
            modules[module.upstream] = module
            swiftPaths.formUnion(module.swift)
        }
    }

    private mutating func addRoot(
        _ path: String, _ target: String?, _ swiftPath: String?, _ tests: String?, _ status: String?
    ) {
        let files = swiftPath.map { [$0] } ?? []
        roots[path] = Match(target: target, files: files, tests: tests, mapped: status != "missing")
        swiftPaths.formUnion(files)
    }

    private mutating func addModules(_ entries: [ModuleMapping]?, under path: String, version: Int) {
        // Legacy maps can describe an entire crate without listing individual modules.
        if version >= 2 || entries?.isEmpty == false { explicitSources.insert(path) }
        for module in entries ?? [] {
            let key = module.upstream.hasPrefix(path + "/") ? module.upstream : path + "/" + module.upstream
            modules[key] = module
            swiftPaths.formUnion(module.swift)
        }
    }

    func resolve(_ path: String) -> Match {
        let module = modules[path]
        var parent = path[...]
        while !parent.isEmpty {
            let key = String(parent)
            if var root = roots[key] {
                if let module {
                    root.target = module.swiftTarget ?? root.target
                    root.files = module.swift
                    root.tests = module.testTarget ?? root.tests
                    root.mapped = root.mapped && module.status != "missing"
                } else if explicitSources.contains(key) && RustScanner.isSourceFile(path) {
                    root.mapped = false
                }
                return root
            }
            guard let slash = parent.lastIndex(of: "/") else { break }
            parent = parent[..<slash]
        }
        return Match(
            target: module?.swiftTarget,
            files: module?.swift ?? [],
            tests: module?.testTarget,
            mapped: module != nil && module?.status != "missing"
        )
    }
}
