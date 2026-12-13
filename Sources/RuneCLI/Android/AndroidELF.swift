import Foundation

/// Resolve each DT_NEEDED edge once. The NDK's own clang wrapper knows
/// which sysroot and API-specific stubs correspond to a target ABI.
struct AndroidELF {
    struct Dependency {
        let file: URL
        var bundle = false
    }

    struct Report {
        var errors: [String] = []
        var undefinedCount = 0
        var resolvedLibraries = 0
        var runtime: [URL] = []
    }

    static func needed(_ dynamic: String) -> [String] {
        dynamic.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            guard let tag = line.range(of: "(NEEDED)"),
                  let title = line[tag.upperBound...].range(of: "Shared library:"),
                  let start = line[title.upperBound...].firstIndex(of: "["),
                  let end = line[start...].firstIndex(of: "]") else { return nil }
            let name = line[line.index(after: start)..<end].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }.androidUnique()
    }

    static func symbols(_ output: String, defined: Bool) -> Set<String> {
        var names = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2 else { continue }
            let offset = fields.count == 2 ? 0 : 1
            let kind = fields[offset]
            if defined ? ["U", "u", "w", "v"].contains(kind) : kind != "U" { continue }
            names.insert(String(fields[offset + 1].prefix { $0 != "@" }))
        }
        return names
    }

    static func inspect(_ library: URL, required: [String], checkSymbols: Bool = true,
                        nm: (URL, Bool) throws -> String,
                        readelf: (URL) throws -> String,
                        resolve: (String) throws -> Dependency?) throws -> Report {
        var report = Report(), missing = Set<String>()
        let name = library.lastPathComponent
        if checkSymbols {
            let defined = symbols(try nm(library, true), defined: true)
            for symbol in required where !defined.contains(symbol) {
                report.errors.append("required exported symbol missing from \(name): \(symbol)")
            }
            missing = symbols(try nm(library, false), defined: false).subtracting(defined)
            report.undefinedCount = missing.count
        }
        var pending = needed(try readelf(library)), seen = Set<String>(), index = 0
        while index < pending.count {
            let dependency = pending[index]
            index += 1
            guard seen.insert(dependency).inserted else { continue }
            try AndroidConfiguration.validateStem(dependency, label: "shared library")
            guard let result = try resolve(dependency) else {
                report.errors.append("DT_NEEDED library not found in NDK sysroot: \(dependency)")
                continue
            }
            report.resolvedLibraries += 1
            if result.bundle { report.runtime.append(result.file) }
            if checkSymbols { missing.subtract(symbols(try nm(result.file, true), defined: true)) }
            pending += needed(try readelf(result.file))
        }
        for symbol in missing.sorted() {
            report.errors.append("unresolved strong undefined symbol in \(name): \(symbol)")
        }
        return report
    }
}

extension AndroidToolchain {
    func resolveLibraries(_ library: URL, for tools: AndroidNDKTools, swiftRuntime: URL?,
                          options: AndroidBuildArgs, using system: ProjectEnvironment) throws -> [URL] {
        guard ProjectEnvironment.isFile(library) else {
            throw CLIError("expected shared library not found after build: \(library.path)")
        }
        // Swift dylibs are distributed with the SDK. Traversal for packaging
        // is required even when the optional symbol audit has been disabled.
        if options.skipSOCheck && swiftRuntime == nil { return [] }
        let sysroot = bin.deletingLastPathComponent().appendingPathComponent("sysroot/usr/lib/\(tools.abi.sysrootTriple)")
        let report = try AndroidELF.inspect(library, required: options.requireSymbols, checkSymbols: !options.skipSOCheck) {
            file, defined in
            try system.androidTool(nm, ["-D", defined ? "--defined-only" : "--undefined-only", file.path])
        } readelf: { file in
            try system.androidTool(readelf, ["-d", file.path])
        } resolve: { name in
            if let swiftRuntime {
                let swift = swiftRuntime.appendingPathComponent(name)
                if ProjectEnvironment.isFile(swift) { return AndroidELF.Dependency(file: swift, bundle: true) }
            }
            if name == "libc++_shared.so" {
                let shared = sysroot.appendingPathComponent(name)
                if ProjectEnvironment.isFile(shared) { return AndroidELF.Dependency(file: shared, bundle: true) }
            }
            let path = try system.androidTool(tools.clang, ["-print-file-name=\(name)"])
            guard !path.isEmpty, path != name, ProjectEnvironment.isFile(system.path(path)) else { return nil }
            return AndroidELF.Dependency(file: system.path(path))
        }
        guard report.errors.isEmpty else {
            throw CLIError("Android .so verification failed for \(library.path):\n  - \(report.errors.joined(separator: "\n  - "))")
        }
        if !options.skipSOCheck {
            system.write("Verified \(library.path): \(report.undefinedCount) strong undefined symbols resolved across \(report.resolvedLibraries) libraries")
        }
        return report.runtime
    }
}
