import Foundation
import Testing
@testable import RuneCLI

@Suite("Toolchain, host and project checks")
struct ProjectDoctorTests {
    @Test func dioxusPinAndCustomDriverOverrides() throws {
        for text in ["dioxus 0.7.10", "DIOXUS-CLI v0.7.10-local", "dx (Dioxus) V0.7.10"] {
            #expect(DioxusCLI.accepts(text, explicit: false, unpinned: false))
        }
        for text in ["dioxus 0.7.11", "dioxus 0.7.100", "dioxus xx0.7.10", "Dioxus 0.7.10.1", "dioxus 0.8.0-alpha.0"] {
            #expect(!DioxusCLI.accepts(text, explicit: false, unpinned: false))
            #expect(DioxusCLI.accepts(text, explicit: true, unpinned: false))
            #expect(DioxusCLI.accepts(text, explicit: false, unpinned: true))
        }
        #expect(!DioxusCLI.accepts("deno 0.7.10", explicit: true, unpinned: false))
        #expect(!DioxusCLI.accepts("deno 2.1.0", explicit: false, unpinned: true))
        #expect(DioxusCLI.accepts("custom fork", explicit: true, unpinned: true))
        #expect(!DioxusCLI.accepts("failed to execute: unavailable", explicit: true, unpinned: true))
        for flag in [" true ", "on", "YES", "1"] { #expect(DioxusCLI.unpinned(flag)) }
        for flag in ["", "0", "false", "enabled"] { #expect(!DioxusCLI.unpinned(flag)) }
    }

    @Test func driverCandidatesAreDeduplicatedAndExplicitMissingPathDoesNotFallback() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        #if os(Windows)
        let file = "dx.exe", separator = ";"
        #else
        let file = "dx", separator = ":"
        #endif
        var system = tmp.environment()
        system.environment["HOME"] = tmp.directory.path
        system.environment["CARGO_HOME"] = tmp.url(".cargo").path
        system.environment["RUNE_DX"] = nil
        system.environment["RUNE_DX_UNPINNED"] = nil
        system.environment["PATH"] = [tmp.url(".cargo/bin"), tmp.url("tools")].map(\.path).joined(separator: separator)
        try tmp.write(".cargo/bin/\(file)", "")
        try tmp.write("tools/\(file)", "")
        let attempts = DioxusCLI.candidates(using: system)
        #expect(attempts.count == 2)
        system.execute = { cmd in
            #expect(cmd.arguments == ["--version"])
            if cmd.executable.contains(".cargo") {
                return .init(status: 0, output: "deno 0.7.10", diagnostic: "")
            }
            return .init(status: 0, output: "", diagnostic: "dioxus-cli 0.7.10\nextra")
        }
        #expect(DioxusCLI.detect(using: system) == .ready(path: attempts[1], version: "dioxus-cli 0.7.10"))
        system.environment["RUNE_DX"] = "missing"
        #expect(DioxusCLI.detect(using: system) == .missing)
        system.environment["RUNE_DX"] = attempts[0].path
        #expect(DioxusCLI.detect(using: system) == .wrongVersion(path: attempts[0], version: "deno 0.7.10"))
        system.environment["RUNE_DX_UNPINNED"] = "yes"
        #expect(DioxusCLI.detect(using: system) == .ready(path: attempts[0], version: "deno 0.7.10"))
        let message = ProjectDoctor.driverMessage(.ready(path: attempts[0], version: "dioxus-cli 0.8.0"))
        #expect(message.contains("unpinned; default pin is 0.7.10"))
    }

    @Test func linuxRuntimeLibrariesPreferVersionedSonamesAndGiveRuntimeHints() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        for library in LinuxRuntimeLibrary.windowing {
            let names = library.names
            var attempted = [String]()
            let result = library.probe(load: { attempted.append($0); return true })
            #expect(result == .loaded(names[0]))
            #expect(attempted == [names[0]])
            #expect(library.probe(load: { $0 == names[1] }) == .loaded(names[1]))
            #expect(library.probe(load: { _ in false }) == .missing)
            let warning = library.status(.missing)
            #expect(warning.contains(library.debian))
            #expect(warning.contains(library.fedora))
            #expect(warning.contains(library.arch))
            #expect(!warning.contains("-dev"))
            #expect(!warning.contains("pkg-config"))
            try tmp.write("lib/\(names[0])", "")
            #expect(library.probe(load: { _ in false }, directories: [tmp.url("lib")]) == .searchPath(names[0]))
            let cache = "\t\(names[0]) (libc6,x86-64) => /usr/lib/\(names[0])\n"
            #expect(library.probe(load: { _ in false }, cache: { cache }) == .ldconfig(names[0]))
            #expect(!LinuxRuntimeLibrary.cacheContains(names[1], in: cache))
            #expect(!LinuxRuntimeLibrary.cacheContains(names[0], in: names[0]))
        }
        #expect(!LinuxRuntimeLibrary.load("librune-this-library-does-not-exist.so.0"))
        #expect(LinuxRuntimeLibrary.paths(" /a:: /b\n \r/c") == ["/a", "/b", "/c"])
        #expect(LinuxRuntimeLibrary.muslNotice("aarch64-unknown-linux-musl") != nil)
        #expect(LinuxRuntimeLibrary.muslNotice("aarch64-unknown-linux-gnu") == nil)
    }

    @Test func doctorChecksSwiftAndCargoProjectsAndReportsEveryConfigurationError() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        let manifest = "Cargo.toml"
        try tmp.write("rune/Cargo.toml", "[workspace]\n")
        try tmp.write(manifest, """
        [package]
        name = 'smoke-app'
        [dependencies]
        rune = {git='https://github.com/anomalyco/rune',rev='aaaaaaaaaaaa'}
        [features]
        hot = ['rune/hot']
        [profile.rune-hot]
        inherits = 'dev'
        """)
        try tmp.write("Package.swift", """
        import PackageDescription
        let package = Package(name: "SwiftSmoke", dependencies: [.package(url: "\(ProjectToolchain.swift.repository)", revision: "\(String(repeating: "a", count: 40))")])
        """)
        try tmp.write("patched-dx", "")
        var lines = [String](), system = tmp.environment()
        system.environment["RUNE_DX"] = "patched-dx"
        system.write = { lines.append($0) }
        system.execute = { command in
            let text: String
            if command.arguments == ["-vV"] { text = "rustc\nhost: x86_64-unknown-linux-gnu" }
            else if command.executable.hasSuffix("patched-dx") { text = "dioxus-cli 0.8.0-patched" }
            else { text = "version 1.0\nTarget: x86_64-unknown-linux-gnu" }
            return .init(status: 0, output: text, diagnostic: "")
        }
        _ = try RuneCLI.project("doctor", ["--manifest-path", manifest, "--rune-manifest", "rune"], using: system)
        #expect(lines.contains { $0.contains("project: smoke-app") })
        #expect(lines.contains { $0.contains("Rune pins: URL, rev, and [patch.crates-io] agree") })
        #expect(lines.contains { $0.contains("hot profile: [profile.rune-hot]") })
        #expect(lines.contains { $0.contains("unpinned; default pin is 0.7.10") })
        #if os(Linux)
        #expect(lines.contains { $0.contains("linux runtime library: libxkbcommon") })
        #expect(lines.contains { $0.contains("linux runtime library: libwayland-client") })
        #endif
        lines.removeAll()
        try ProjectDoctor.run(.init(), using: system)
        #expect(lines.contains { $0.contains("project: SwiftSmoke") })
        #expect(lines.contains { $0.contains("swift: version 1.0") })
        #expect(lines.contains { $0.contains("host target: x86_64-unknown-linux-gnu") })
        try tmp.write("rune.toml", "[dev]\nport = 65536\n")
        system.execute = { _ in .init(status: 1, output: "", diagnostic: "missing") }
        #expect(throws: CLIError("doctor reported 2 error(s)")) { try ProjectDoctor.run(.init(), using: system) }
        #expect(throws: CLIError.self) { try ProjectDoctor.run(.init(manifestPath: "absent"), using: system) }
    }
}
