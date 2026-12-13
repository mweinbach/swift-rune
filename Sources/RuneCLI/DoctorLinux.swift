import Foundation
#if os(Linux) && canImport(Glibc)
import Glibc
#endif

struct LinuxRuntimeLibrary: Equatable {
    let name: String
    let names: [String]
    let debian: String
    let fedora: String
    let arch: String

    static let windowing = [
        Self(name: "libxkbcommon", names: ["libxkbcommon.so.0", "libxkbcommon.so"],
             debian: "libxkbcommon0", fedora: "libxkbcommon", arch: "libxkbcommon"),
        Self(name: "libwayland-client", names: ["libwayland-client.so.0", "libwayland-client.so"],
             debian: "libwayland-client0", fedora: "wayland-client", arch: "wayland"),
    ]

    enum Probe: Equatable {
        case loaded(String)
        case searchPath(String)
        case ldconfig(String)
        case missing
    }

    static func load(_ name: String) -> Bool {
        #if os(Linux) && canImport(Glibc)
        guard let handle = dlopen(name, RTLD_LAZY | RTLD_LOCAL) else { return false }
        _ = dlclose(handle)
        return true
        #else
        return false
        #endif
    }

    static func paths(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ":\n\r"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func searchPaths(host: String, using system: ProjectEnvironment) -> [URL] {
        let arch = String(host.split(separator: "-").first ?? "")
        var paths = Self.paths(system.environment["LD_LIBRARY_PATH"] ?? "")
        if let contents = try? ProjectEnvironment.read(system.path("/etc/ld-musl-\(arch).path")) {
            paths += Self.paths(contents)
        }
        paths += ["/lib/\(arch)-linux-gnu", "/usr/lib/\(arch)-linux-gnu",
                  "/lib64", "/usr/lib64", "/lib", "/usr/local/lib", "/usr/lib"]
        return paths.map { system.path($0) }
    }

    static func cacheContains(_ name: String, in text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains { line in
            line.contains("=>") && line.split(whereSeparator: \.isWhitespace).first.map(String.init) == name
        }
    }

    static func cache(using system: ProjectEnvironment) -> String {
        for tool in ["ldconfig", "/sbin/ldconfig", "/usr/sbin/ldconfig"] {
            if let result = try? system.run(tool, ["-p"]), result.status == 0 { return result.output }
        }
        return ""
    }

    func probe(load: (String) -> Bool = Self.load, directories: [URL] = [],
               cache: () -> String = { "" }) -> Probe {
        if let name = names.first(where: load) { return .loaded(name) }
        if let name = names.first(where: { name in
            directories.contains { ProjectEnvironment.isFile($0.appendingPathComponent(name)) }
        }) { return .searchPath(name) }
        let contents = cache()
        if let name = names.first(where: { Self.cacheContains($0, in: contents) }) { return .ldconfig(name) }
        return .missing
    }

    func status(_ probe: Probe) -> String {
        let key = "linux runtime library: \(name)"
        switch probe {
        case .loaded(let file): return "[ok]   \(key) (\(file) loaded via dlopen)"
        case .searchPath(let file): return "[ok]   \(key) (\(file) found in library search path)"
        case .ldconfig(let file): return "[ok]   \(key) (\(file) found via ldconfig)"
        case .missing:
            return "[warn] \(key) (\(names.first ?? name)) not found. Windowed apps may need this library. Debian/Ubuntu \(debian), Fedora \(fedora), Arch \(arch)."
        }
    }

    static func muslNotice(_ host: String) -> String? {
        guard host.contains("musl") else { return nil }
        return #"[info] linux musl: use `RUSTFLAGS="-C target-feature=-crt-static"` for dlopen in windowed binaries. Headless builds support static linking."#
    }

    static func report(_ host: String, project: ProjectToolchain, using system: ProjectEnvironment) {
        #if os(Linux)
        #if canImport(Glibc)
        for library in windowing { system.write(library.status(library.probe())) }
        #else
        let paths = searchPaths(host: host, using: system)
        var cached: String?
        for library in windowing {
            let probe = library.probe(directories: paths, cache: {
                if cached == nil { cached = cache(using: system) }
                return cached ?? ""
            })
            system.write(library.status(probe))
        }
        #endif
        if project == .cargo, let note = muslNotice(host) { system.write(note) }
        #endif
    }
}
