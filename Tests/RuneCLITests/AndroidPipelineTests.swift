import Foundation
import Testing
@testable import RuneCLI

/// Emulate the tools at the CLIProcess boundary. All discovery, metadata,
/// staging, JAR/APK bytes, publication, and adb selection are production code.
private final class AndroidFixture {
    let files: ProjectScratch
    var calls: [CLIProcess] = []
    var log = [String]()
    var device = ProjectOutput(status: 0, output: "arm64-v8a\n", diagnostic: "")
    var failSignatureCheck = false
    let swift: Bool
    private let initial: ProjectEnvironment

    init(swift: Bool) throws {
        let files = try ProjectScratch()
        self.files = files
        self.swift = swift
        initial = try files.androidSystem(host: .current(), kotlin: !swift)
        try files.write("AndroidManifest.xml", """
        <manifest xmlns:android="http://schemas.android.com/apk/res/android" package="org.demo">
          <uses-sdk android:minSdkVersion="24"/>
          <application><activity android:name=".Loader">
            <meta-data android:name="android.app.lib_name" android:value="Demo"/>
            <intent-filter>
              <action android:name="android.intent.action.MAIN"/>
              <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
          </activity></application>
        </manifest>
        """)
        if swift {
            try files.write("Package.swift", "// swift-tools-version: 6.4\n")
            try files.write("sdk-android.artifactbundle/info.json", """
            {"artifacts":{"swift-6.4-android":{"type":"swiftSDK"}}}
            """)
            for arch in ["aarch64", "x86_64"] {
                try files.write("sdk-android.artifactbundle/swift-android/swift-resources/usr/lib/swift-\(arch)/android/libswiftCore.so", arch)
            }
            try files.write("android/src/main/java/dev/rune/RuneActivity.java", "")
            try files.write("Sources/Rune/Resources/GL/frame.vert", "shader")
            try files.write("Sources/Rune/Resources/Fonts/Demo.ttf", "font")
        } else {
            try files.write("Cargo.toml", """
            [package]
            name = "demo-app"
            version = "0.1.0"
            [package.metadata.rune.android]
            features = ["example"]
            """)
            try files.write("pinned/android/src/main/java/dev/rune/RuneActivity.kt", "")
            try files.write("res/values/strings.xml", "")
            try files.write("extra/Custom.java", "")
            try files.write("release.jks", "signed")
        }
    }

    func system() -> ProjectEnvironment {
        var system = initial
        system.environment["RUNE_SWIFT_SDK"] = files.url("sdk-android.artifactbundle").path
        system.write = { self.log.append($0) }
        system.execute = { try self.simulate($0) }
        return system
    }

    func called(_ tool: String) -> [CLIProcess] {
        calls.filter { URL(fileURLWithPath: $0.executable).deletingPathExtension().lastPathComponent == tool }
    }

    private func simulate(_ original: CLIProcess) throws -> ProjectOutput {
        var command = original
        if let env = original.environment, let executable = env["RUNE_ANDROID_BATCH_ARG_0"] {
            command.executable = String(executable.dropFirst().dropLast())
            command.arguments = original.arguments.dropFirst(4).compactMap {
                env[String($0.dropFirst().dropLast())].map { String($0.dropFirst().dropLast()) }
            }
        }
        calls.append(command)
        let args = command.arguments
        let tool = URL(fileURLWithPath: command.executable).deletingPathExtension().lastPathComponent
        func ok(_ text: String = "") -> ProjectOutput { ProjectOutput(status: 0, output: text, diagnostic: "") }
        func after(_ flag: String) throws -> String {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { throw CLIError("missing \(flag) in \(args)") }
            return args[i + 1]
        }
        func path(_ flag: String) throws -> URL { URL(fileURLWithPath: try after(flag)) }
        switch tool {
        case "adb": return args.contains("getprop") ? device : ok()
        case "swift":
            let triple = try after("--triple")
            let product = try after("--product")
            try files.write(".build/\(triple)/debug/lib\(product).so", "swift-native")
        case "cargo" where args.first == "metadata":
            let data = try JSONSerialization.data(withJSONObject: [
                "target_directory": files.url("target").path,
                "packages": [
                    ["name": "demo-app", "targets": [["kind": ["cdylib"], "name": "demo-app"]]],
                    ["name": "rune", "manifest_path": files.url("pinned/Cargo.toml").path],
                ],
            ])
            return ok(String(decoding: data, as: UTF8.self))
        case "cargo":
            let profile = args.contains("--release") ? "release" : "debug"
            try files.write("target/\(after("--target"))/\(profile)/libdemo_app.so", "cargo-native")
        case "llvm-nm":
            if args.contains("--undefined-only") { return ok(swift ? "U swift_retain" : "") }
            if args.last?.hasSuffix("libswiftCore.so") == true { return ok("T swift_retain") }
            return ok(swift ? "T ANativeActivity_onCreate" : "T JNI_OnLoad\n T bridge")
        case "llvm-readelf":
            if swift && args.last?.hasSuffix("libswiftCore.so") == false {
                return ok("0x1 (NEEDED) Shared library: [libswiftCore.so]")
            }
        case "aapt2":
            if args.contains("--java") { try Data().write(to: path("--java").appendingPathComponent("R.java")) }
            let base = try AndroidZIP.write([.init(name: "AndroidManifest.xml", data: Data("binary".utf8))])
            try base.write(to: path("-o"))
        case "kotlinc", "javac":
            let directory = try path("-d")
            if directory.pathExtension == "jar" { try Data().write(to: directory) }
            else { try Data().write(to: directory.appendingPathComponent("\(tool).class")) }
        case "d8":
            let directory = try path("--output")
            for part in ["classes10.dex", "classes2.dex", "classes.dex"] {
                try Data(part.utf8).write(to: directory.appendingPathComponent(part))
            }
        case "keytool": try Data().write(to: path("-keystore"))
        case "zipalign" where args.first == "-c": break
        case "zipalign": try FileManager.default.copyItem(atPath: args[4], toPath: args[5])
        case "apksigner" where args.first == "sign":
            try FileManager.default.copyItem(atPath: try #require(args.last), toPath: after("--out"))
        case "apksigner":
            if failSignatureCheck { return .init(status: 1, output: "", diagnostic: "invalid signature") }
        default: throw CLIError("unexpected command \(tool) \(args)")
        }
        return ok()
    }
}

@Suite("Android build, sign, install and launch")
struct AndroidPipelineTests {
    @Test func swiftDryRunNeverTouchesBuildOrDevice() throws {
        let fixture = try AndroidFixture(swift: true)
        defer { fixture.files.remove() }
        let response = try AndroidCommand(["run", "-p", "Demo", "--dry-run"]).run(using: fixture.system())
        #expect(response.contains("Demo-arm64-v8a.apk"))
        #expect(response.contains("org.demo/org.demo.Loader"))
        #expect(response.contains("swift-6.4-android"))
        #expect(fixture.calls.isEmpty)
        #expect(!fixture.files.url(".build").androidDirectory)
    }

    @Test func swiftPackagesRuntimeAndAssetsForEachDeviceABI() throws {
        let fixture = try AndroidFixture(swift: true)
        defer { fixture.files.remove() }
        let command = try AndroidCommand(["run", "-p", "Demo", "--abi=arm64-v8a,x86_64", "--split-per-abi", "-s", "device",
                                          "--activity=.Other", "--inspect-socket", "localhost:8888"])
        let result = try command.run(using: fixture.system())
        #expect(result.contains("Launched org.demo/org.demo.Other"))
        let calls = fixture.called("swift")
        #expect(calls.count == 2)
        #expect(calls[0].arguments.contains("aarch64-unknown-linux-android24"))
        #expect(calls[1].arguments.contains("x86_64-unknown-linux-android24"))
        #expect(fixture.called("javac").first?.arguments.prefix(2) == ["--release", "8"])
        #expect(fixture.called("kotlinc").isEmpty)
        #expect(fixture.called("keytool").count == 1)
        for abi in [AndroidABI.arm64, .x86_64] {
            let file = fixture.files.url(".build/android/Demo/Demo-\(abi.rawValue).apk")
            let entries = try AndroidZIP.read(Data(contentsOf: file))
            #expect(entries.map(\.name) == ["AndroidManifest.xml", "classes.dex", "classes2.dex", "classes10.dex",
                "assets/GL/frame.vert", "assets/Fonts/Demo.ttf", "lib/\(abi.rawValue)/libDemo.so",
                "lib/\(abi.rawValue)/libswiftCore.so"])
            #expect(entries.last?.payload == Data(abi.swiftArch.utf8))
        }
        let adb = fixture.called("adb")
        #expect(adb.count == 3)
        #expect(adb[1].arguments.last?.hasSuffix("Demo-arm64-v8a.apk") == true)
        #expect(adb[2].arguments == ["-s", "device", "shell", "am", "start", "-n", "'org.demo/org.demo.Other'",
                                     "--es", "dev.rune.INSPECT_SOCKET", "'localhost:8888'"])
    }

    @Test func cargoUniversalAndReleaseCredentials() throws {
        let fixture = try AndroidFixture(swift: false)
        defer { fixture.files.remove() }
        let command = try AndroidCommand(["build", "--abi=x86,arm64-v8a", "--source=extra", "--features=custom",
                                          "--no-default-features", "--require-symbol=bridge", "--release", "--out-dir=out"])
        var system = fixture.system()
        system.environment["RUNE_ANDROID_KEYSTORE"] = "release.jks"
        system.environment["RUNE_ANDROID_STORE_PASS"] = "signing-secret"
        system.environment["RUNE_ANDROID_KEY_ALIAS"] = "prod"
        _ = try command.run(using: system)
        let apk = fixture.files.url("out/demo-app-universal.apk")
        let names = try AndroidZIP.read(Data(contentsOf: apk)).map(\.name)
        #expect(names.suffix(2) == ["lib/x86/libdemo_app.so", "lib/arm64-v8a/libdemo_app.so"])
        let cargo = fixture.called("cargo")
        #expect(cargo.count == 3)
        #expect(cargo[0].arguments.first == "metadata" && !cargo[0].arguments.contains("--no-deps"))
        #expect(cargo[1].arguments.contains("example,custom") && cargo[1].arguments.contains("--no-default-features"))
        #expect(cargo[1].environment?["CARGO_TARGET_I686_LINUX_ANDROID_LINKER"]?.contains("i686-linux-android23-clang") == true)
        #expect(cargo[2].environment?["CC_aarch64_linux_android"]?.contains("aarch64-linux-android23-clang") == true)
        #expect(fixture.called("keytool").isEmpty)
        #expect(fixture.called("aapt2").count == 2)
        let kotlin = try #require(fixture.called("kotlinc").first)
        #expect(kotlin.arguments.contains { $0.hasSuffix("R.java") })
        #expect(kotlin.arguments.contains { $0.hasSuffix("Custom.java") })
        let sign = try #require(fixture.called("apksigner").first)
        #expect(sign.environment?["RUNE_APKSIGNER_KS_PASS"] == "signing-secret")
        #expect(fixture.calls.allSatisfy { $0.environment?["RUNE_ANDROID_STORE_PASS"] == nil })
        #expect(!fixture.calls.flatMap(\.arguments).contains("signing-secret"))
        #expect(!fixture.log.joined().contains("signing-secret"))
        #expect(fixture.called("zipalign").last?.arguments.prefix(4) == ["-c", "-P", "16", "4"])
    }

    @Test func invalidSignatureKeepsThePreviousAPKAndSkipsInstall() throws {
        let fixture = try AndroidFixture(swift: false)
        defer { fixture.files.remove() }
        try fixture.files.write("out/demo-app-arm64-v8a.apk", "prior")
        fixture.failSignatureCheck = true
        let command = try AndroidCommand(["run", "-o", "out"])
        do {
            _ = try command.run(using: fixture.system())
            Issue.record("signature rejection was ignored")
        } catch let error as CLIError {
            #expect(error.message.contains("invalid signature"))
        }
        #expect(try fixture.files.read("out/demo-app-arm64-v8a.apk") == "prior")
        #expect(fixture.called("adb").count == 1)
    }

    @Test func adbFailuresAndNoLaunch() throws {
        let fixture = try AndroidFixture(swift: false)
        defer { fixture.files.remove() }
        let command = try AndroidCommand(["run", "--rune-kotlin-dir", "pinned/android/src/main/java/dev/rune", "--no-launch"])
        for error in ["more than one device/emulator", "no devices/emulators found", "device offline"] {
            fixture.device = .init(status: 1, output: "", diagnostic: error)
            #expect(throws: CLIError.self) { try command.run(using: fixture.system()) }
        }
        #expect(fixture.called("cargo").isEmpty)
        fixture.device = .init(status: 0, output: "x86\n", diagnostic: "")
        _ = try command.run(using: fixture.system())
        #expect(fixture.called("cargo").first?.arguments.contains("--no-deps") == true)
        let last = try #require(fixture.called("adb").last)
        #expect(last.arguments.first == "install")
        #expect(last.arguments.last?.hasSuffix("demo-app-x86.apk") == true)
    }
}
