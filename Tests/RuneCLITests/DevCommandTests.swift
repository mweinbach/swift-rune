import Foundation
import Testing
@testable import RuneCLI

@Suite("Development child launch and source updates")
struct DevCommandTests {
    private func cargo(_ tmp: ProjectScratch) throws -> ProjectEnvironment {
        try tmp.write("app/Cargo.toml", """
        [package]
        name = 'demo'
        edition = '2024'
        [features]
        hot = []
        """)
        try tmp.write("app/Cargo.lock", "version = 4")
        try tmp.write("app/src/main.rs", "fn main() {}")
        try tmp.write("app/src/view.rs", "fn view() -> u32 { 1 }")
        try tmp.write("app/rune.toml", "[dev]\nport=18001\n")
        var env = tmp.environment()
        env.environment["XDG_CACHE_HOME"] = tmp.url("cache").path
        env.environment["LOCALAPPDATA"] = tmp.url("cache").path
        env.environment["HOME"] = tmp.url("home").path
        env.environment["RUSTFMT"] = "rune-missing-tool-for-offline-test"
        return env
    }

    @Test func helpAndBatchedNotifications() throws {
        let help = try RuneCLI.run(["help", "dev"])
        #expect(help == (try RuneCLI.run(["dev", "--help"])))
        #expect(help.contains("--mode"))
        #expect(help.contains("--no-interactive"))
        #expect(try RuneCLI.run([]).contains("dev "))
        #expect(DevCommand.preview(["a", "b"]) == "a, b")
        #expect(DevCommand.preview(["1", "2", "3", "4", "5"]) == "1, 2, 3 (+2 more)")
    }

    @Test func cargoHotDriverUsesGuardedMirrorAndValidatesBeforeWriting() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        let system = try cargo(tmp)
        let args = DevOptions(manifestPath: "app/Cargo.toml", mode: .hot, interactive: false, jobs: 5, targetDir: "out")
        let config = try DevConfiguration(args, using: system)
        let dx = tmp.url("dx")
        var cache = ProjectFileCache()
        var launch = try DevLaunch(config: config, driver: .cargoHot(dx: dx, windowsOptInNotice: false),
                                   clearFingerprints: false, cache: &cache, handoff: nil, using: system)
        let mirror = try #require(launch.mirror)
        #expect(launch.command.executable == dx.path)
        #expect(launch.command.arguments.contains("18001"))
        #expect(launch.command.environment?["RUSTC_WRAPPER"] == "")
        #expect(launch.command.environment?["CARGO_INCREMENTAL"] == "1")
        #expect(launch.command.environment?["CARGO_BUILD_JOBS"] == "5")
        #expect(launch.command.environment?["CARGO_TARGET_DIR"] == config.target(using: system).path)
        #expect(launch.command.environment?["RUNE_HOT"] == "1")
        #expect(launch.command.environment?["RUNE_DEV_GUARDED"] == "1")
        #expect(launch.command.directory?.path != tmp.url("app").path)
        #expect(!launch.interactive)
        let key = launch.layout.crateKey + "/src/view.rs"
        let destination = try mirror.destination(key)
        let original = try ProjectWatch.read(destination)
        var modified = launch.baseline
        modified[key] = Data("fn view( {".utf8)
        guard case .waitForSyntax(let bad, _) = launch.decide(modified) else {
            Issue.record("Incomplete edits must not reach dx")
            return
        }
        #expect(bad == key)
        #expect(try ProjectWatch.read(destination) == original)
        let next = Data("fn view() -> u32 { 2 }".utf8)
        modified[key] = next
        #expect(launch.decide(modified) == .patch(files: [key]))
        #expect(try launch.patch([key], snapshot: modified))
        #expect(try ProjectWatch.read(destination) == next)
        #expect(try ProjectWatch.read(tmp.url("app/src/view.rs")) == original)
        #expect(launch.decide(modified) == nil)
    }

    @Test func swiftProductNameAndTargetPathSelectOnlyPluginFiles() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("Package.swift", """
        let package = Package(
            name: "demo", products: [.executable(name: "my-app", targets: ["Host"])],
            targets: [.executableTarget(name: "Host", dependencies: [.product(name: "RuneDynamicRuntime", package: "swift-rune")], path: "Clients/Main")]
        )
        """)
        try tmp.write("Clients/Main/App.swift", "@main enum Main { static func main() {} }")
        try tmp.write("Clients/Main/UI/View.swift", "func view() -> String { \"@main\" }")
        try tmp.write("Clients/Main/Images.swift", "struct ImageModel {}")
        try tmp.write("Clients/Main/Plugin.swift", "@_cdecl(\"rune_hot_create_plugin\") func create() {}")
        try tmp.write("Clients/MainDemo/Side.swift", "func other() {}")
        let system = tmp.environment()
        let args = DevOptions(features: ["Text"], mode: .hot, jobs: 2, targetDir: "out",
                              appArgs: ["-a", "two words", ""])
        let config = try DevConfiguration(args, using: system)
        let target = try SwiftDevTarget(config)
        #expect(config.meta.hasHotFeature)
        #expect(target.product == "my-app")
        #expect(target.name == "Host")
        let expected = ["run", "--package-path", config.project.directory.path, "--jobs", "2",
                        "--scratch-path", config.target(using: system).path, "--traits", "Text",
                        "my-app", "-a", "two words", ""]
        var cache = ProjectFileCache()
        let launch = try DevLaunch(config: config, driver: .swiftHot, clearFingerprints: false,
                                   cache: &cache, handoff: nil, using: system)
        #expect(launch.command.arguments == expected)
        #expect(launch.command.environment?["RUNE_DEV_HOT"] == "1")
        let plugin = try #require(launch.plugin)
        #expect(launch.command.environment?["RUNE_DEV_HOT_DIR"] == plugin.scratch.directory.path)
        #expect(!plugin.isConnected)
        #expect(plugin.canApply(["external/Clients/Main/UI/View.swift", "external/Clients/Main/Images.swift"]))
        #expect(!plugin.canApply(["external/Clients/Main/App.swift"]))
        #expect(!plugin.canApply(["external/Clients/MainDemo/Side.swift"]))
    }

    @Test func swiftCompilerKeepsImportsAndDropsExecutableOutputFlags() throws {
        let description = """
        {"swiftCommands":{
          "Main":{"moduleName":"App","importPath":"/modules","otherArguments":[
            "-target","target","-Xcc","-fmodule-map-file=/lib/module.modulemap","-DDEBUG","-I","/local",
            "-package-name","light","-output-file-map","/build/app.yml","-Xfrontend","-entry-point-function-name",
            "-Xfrontend","App_main","-index-store-path","/idx","-D","SPECIAL","-o","app"
          ]},
          "Side":{"moduleName":"Other","otherArguments":["-DOTHER"]}
        }}
        """
        let imports = try JSONDecoder().decode(SwiftDevImports.self, from: Data(description.utf8))
        #expect(imports.arguments(for: "App") == ["-I", "/modules", "-target", "target", "-Xcc",
            "-fmodule-map-file=/lib/module.modulemap", "-DDEBUG", "-I", "/local", "-package-name", "light", "-D", "SPECIAL"])
        #expect(imports.arguments(for: "Missing").isEmpty)
    }

    #if os(macOS) || os(Linux)
    @Test func dxExitCodeIsPreserved() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        let system = try cargo(tmp)
        let args = DevOptions(manifestPath: "app/Cargo.toml", mode: .hot, interactive: false)
        let config = try DevConfiguration(args, using: system)
        try tmp.write("fixture-dx", "#!/bin/sh\nexit 47\n")
        let dx = tmp.url("fixture-dx")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dx.path)
        do {
            try DevCommand(args, using: system).watch(config, driver: .cargoHot(dx: dx, windowsOptInNotice: false))
            Issue.record("Failed dx exit was lost")
        } catch let error as CLIError {
            #expect(error.code == 47)
            #expect(error.message == "dx exited with status 47")
        }
    }

    @Test func nativeWatchPatchesThenRelaunchesWithFreshConfig() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        var system = try cargo(tmp)
        let args = DevOptions(manifestPath: "app/Cargo.toml", mode: .hot, interactive: false)
        let config = try DevConfiguration(args, using: system)
        system.environment["FIXTURE_ROOT"] = tmp.directory.path
        try tmp.write("fixture-dx", """
        #!/bin/sh
        set -eu
        out="$FIXTURE_ROOT/launches"
        if [ -f "$out" ]; then
            echo "$*" >> "$out"
            exit 0
        fi
        echo "$*" > "$out"
        printf 'fn view() -> u32 { 2 }' > "$FIXTURE_ROOT/app/src/view.rs"
        n=0
        while [ "$(cat src/view.rs)" != 'fn view() -> u32 { 2 }' ]; do
            n=$((n + 1))
            [ "$n" -lt 120 ] || exit 41
            sleep 0.05
        done
        printf '[dev]\\nport=18002\\n' > "$FIXTURE_ROOT/app/rune.toml"
        sleep 8
        exit 42
        """)
        let dx = tmp.url("fixture-dx")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dx.path)
        var logs = [String]()
        system.write = { logs.append($0) }
        try DevCommand(args, using: system).watch(config, driver: .cargoHot(dx: dx, windowsOptInNotice: false))
        let launches = try tmp.read("launches").split(separator: "\n")
        #expect(launches.count == 2)
        #expect(launches.first?.contains("--port 18001") == true)
        #expect(launches.last?.contains("--port 18002") == true)
        #expect(logs.contains { $0.contains("patched external/src/view.rs") })
        #expect(logs.contains { $0.contains("restart needed") })
    }
    #endif
}
