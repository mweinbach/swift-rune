import Foundation
import Testing
@testable import RuneCLI

@Suite("Local development workspace mirror")
struct DevMirrorTests {
    @Test func discoveryStagesTransitiveDependenciesAndOnlyRequiredWorkspaceMembers() throws {
        let project = try ProjectScratch(), cache = try ProjectScratch()
        defer { project.remove(); cache.remove() }
        try project.write("Cargo.toml", """
        [workspace]
        members = ['apps/*', 'crates/*', 'tools/*']
        default-members = ['apps/demo', 'apps/ignored']
        exclude = ['tools/excluded']
        [workspace.dependencies]
        shared = {path='crates/shared'}
        [patch.crates-io]
        tool = {path='tools/excluded'}
        """)
        try project.write(".cargo/config.toml", "# project flags")
        try project.write("Cargo.lock", "version = 4")
        try project.write("apps/demo/Cargo.toml", """
        [package]
        name='demo'
        [dependencies]
        shared = {workspace = true}
        """)
        try project.write("apps/demo/src/main.rs", "fn main() {}")
        try project.write("apps/ignored/Cargo.toml", "[package]\nname='ignored'\n")
        try project.write("crates/shared/Cargo.toml", """
        [package]
        name='shared'
        [target.'cfg(unix)'.build-dependencies]
        transitive = {path = '../transitive'}
        """)
        try project.write("crates/transitive/Cargo.toml", "[package]\nname='transitive'\n")
        try project.write("tools/excluded/Cargo.toml", "[package]\nname='excluded'\n")
        try project.write("apps/demo/src/stale.rs", "old")
        let system = project.environment()
        let config = try DevConfiguration(.init(manifestPath: "apps/demo/Cargo.toml"), using: system)
        #expect(config.defaultTarget.path == project.url("target").resolvingSymlinksInPath().path)
        let layout = try DevProjectLayout.discover(config.project, using: system)
        #expect(layout.crateKey == "external/apps/demo")
        #expect(layout.packageDirs == ["apps/demo", "crates/shared", "crates/transitive", "tools/excluded"])
        #expect(layout.topFiles == [".cargo/config.toml", "Cargo.lock", "Cargo.toml"])
        var fileCache = ProjectFileCache()
        let inputs = try fileCache.scan(layout.sourceEntries())
        let mirror = DevMirror(directory: cache.directory, crateKey: layout.crateKey)
        try mirror.synchronize(inputs)
        let root = try ProjectTOML.read(cache.url("external/Cargo.toml")).root
        #expect(root["workspace"]?["members"]?.strings == ["apps/demo", "crates/shared", "crates/transitive"])
        #expect(root["workspace"]?["default-members"]?.strings == ["apps/demo"])
        #expect(try cache.read("external/apps/demo/src/main.rs") == "fn main() {}")
        #expect(try cache.read("external/.cargo/config.toml") == "# project flags")
        #expect(!ProjectEnvironment.isFile(cache.url("external/apps/ignored/Cargo.toml")))
        try cache.write("external/target/extra", "preserve")
        try FileManager.default.removeItem(at: project.url("apps/demo/src/stale.rs"))
        try project.write("apps/demo/src/main.rs", "fn main() { start() }")
        let newInputs = try fileCache.scan(layout.sourceEntries())
        try mirror.synchronize(newInputs)
        #expect(!ProjectEnvironment.isFile(cache.url("external/apps/demo/src/stale.rs")))
        #expect(try cache.read("external/target/extra") == "preserve")
        #expect(try cache.read("external/apps/demo/src/main.rs") == "fn main() { start() }")
        try FileManager.default.removeItem(at: project.url("Cargo.lock"))
        #expect(try !mirror.syncGeneratedLockfile(layout, workspace: config.project.workspace, snapshot: newInputs))
        #expect(!ProjectEnvironment.isFile(project.url("Cargo.lock")))
    }

    @Test func standaloneLockIsCopiedOnlyIfTheHostIsMissingAndKeysCannotEscapeTheRoot() throws {
        let tmp = try ProjectScratch(), cache = try ProjectScratch()
        defer { tmp.remove(); cache.remove() }
        let system = tmp.environment()
        try tmp.write("Cargo.toml", "[package]\nname='test-app'\n")
        let selected = try ProjectLocation(nil, using: system)
        let layout = try DevProjectLayout.discover(selected, using: system)
        var files = ProjectFileCache()
        let snapshot = try files.scan(layout.sourceEntries())
        let mirror = DevMirror(directory: cache.directory, crateKey: layout.crateKey)
        try mirror.synchronize(snapshot)
        try cache.write("external/Cargo.lock", "version = 4")
        #expect(try mirror.syncGeneratedLockfile(layout, workspace: selected.workspace, snapshot: snapshot))
        try cache.write("external/Cargo.lock", "changed")
        #expect(try !mirror.syncGeneratedLockfile(layout, workspace: selected.workspace, snapshot: snapshot))
        #expect(try tmp.read("Cargo.lock") == "version = 4")
        for bad in ["../other", "/absolute", "external/../old", "external//main", "C:/elsewhere", "external/a\\b"] {
            #expect(throws: CLIError.self) { try mirror.destination(bad) }
        }
        #if !os(Windows)
        try FileManager.default.createSymbolicLink(at: cache.url("external/link"), withDestinationURL: tmp.directory)
        try cache.write(".inputs.json", #"["external/link/Cargo.lock", "external/../.inputs.json"]"#)
        try mirror.synchronize(snapshot)
        #expect(try tmp.read("Cargo.lock") == "version = 4")
        #expect(throws: CLIError.self) { try mirror.destination("external/link/Cargo.toml") }
        #endif
        let path = DevProjectLayout.mirrorDirectory(for: selected.manifest, using: system)
        #expect(path.lastPathComponent.hasPrefix("mirror-"))
        #expect(path.lastPathComponent.count == 19)
    }

    @Test func binSelectionRespectsPackageOverridesDefaultRunAndAutobinsAndOnlyTouchesSelectedFile() throws {
        let cache = try ProjectScratch()
        defer { cache.remove() }
        let demo = "external/apps/demo", tools = "external/tools"
        var inputs: ProjectSnapshot = [
            "\(demo)/Cargo.toml": Data("[package]\nname='demo'\ndefault-run='debugger'\n".utf8),
            "\(demo)/src/main.rs": Data("main".utf8),
            "\(demo)/src/bin/debugger.rs": Data("debugger".utf8),
            "\(demo)/src/bin/other/main.rs": Data("other".utf8),
            "\(demo)/src/bin/other/more.rs": Data("unrelated".utf8),
            "\(tools)/Cargo.toml": Data("""
            [package]
            name='kit'
            autobins=false
            [[bin]]
            name='custom'
            path='./run/start.rs'
            [[bin]]
            name='implicit'
            """.utf8),
            "\(tools)/run/start.rs": Data("custom".utf8),
            "\(tools)/src/bin/implicit/main.rs": Data("implicit".utf8),
            "\(tools)/src/main.rs": Data("excluded".utf8),
        ]
        let mirror = DevMirror(directory: cache.directory, crateKey: demo)
        #expect(mirror.binEntryKeys(in: inputs) == ["\(demo)/src/bin/debugger.rs"])
        #expect(mirror.binEntryKeys(in: inputs, bin: "other") == ["\(demo)/src/bin/other/main.rs"])
        #expect(mirror.binEntryKeys(in: inputs, bin: "demo") == ["\(demo)/src/main.rs"])
        #expect(mirror.binEntryKeys(in: inputs, package: "kit") == ["\(tools)/run/start.rs", "\(tools)/src/bin/implicit/main.rs"])
        #expect(mirror.binEntryKeys(in: inputs, package: "kit", bin: "implicit") == ["\(tools)/src/bin/implicit/main.rs"])
        #expect(mirror.binEntryKeys(in: inputs, package: "missing", bin: "missing").count == 3)
        inputs["\(demo)/Cargo.toml"] = Data("[package]\nname='demo'\nautobins=false\n".utf8)
        #expect(mirror.binEntryKeys(in: inputs) == ["\(demo)/src/main.rs"])
        try mirror.synchronize(inputs)
        let path = cache.url("\(tools)/run/start.rs")
        let old = Date().addingTimeInterval(2)
        let fm = FileManager.default
        try fm.setAttributes([.modificationDate:old], ofItemAtPath: path.path)
        let touched = try mirror.touchBinEntries(inputs, package: "kit", bin: "custom")
        #expect(touched.map(\.path) == [path.path])
        #expect(try Data(contentsOf: path) == Data("custom".utf8))
        let new = try #require(fm.attributesOfItem(atPath: path.path)[.modificationDate] as? Date)
        #expect(new > old)
    }

    @Test func invalidatingWarmLinksLeavesThirdPartyUnitsAndBuildScriptsAlone() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        let root = "rune-hot"
        let erase = [".fingerprint/demo-app-abc/lib", ".fingerprint/rune-aa/units",
                     ".fingerprint/rune_ui-dead/lib", "build/demo_app/hash/fingerprint/entry",
                     "build/rune-ui/hash/fingerprint"]
        let keep = [".fingerprint/demo-app-zz/lib", ".fingerprint/other-aa/lib",
                    ".fingerprint/rune_core-0123/run-build-script-build", ".fingerprint/rune_core-0123/invoked.timestamp",
                    "build/other/hash/fingerprint", "build/rune/x/run/info", "build/rune/x/fingerprint/entry"]
        for file in erase + keep { try tmp.write("\(root)/\(file)", "fixture") }
        #expect(DevFingerprints.manifestChanged(["src/Cargo.lock"]))
        #expect(DevFingerprints.manifestChanged([#"root\.cargo\config.toml"#]))
        #expect(!DevFingerprints.manifestChanged(["myCargo.toml", "src/foo.rs", "target/config.toml"]))
        #expect(DevFingerprints.clear(target: tmp.directory, package: "demo-app") == erase.count)
        for file in erase { #expect(!ProjectEnvironment.isFile(tmp.url("\(root)/\(file)"))) }
        for file in keep { #expect(ProjectEnvironment.isFile(tmp.url("\(root)/\(file)"))) }
        #expect(DevFingerprints.clear(target: tmp.directory, package: "demo-app") == 0)
    }
}
