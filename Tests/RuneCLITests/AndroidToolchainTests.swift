import Foundation
import Testing
@testable import RuneCLI

extension ProjectScratch {
    func androidSystem(host: AndroidBuildHost, kotlin: Bool = true) throws -> ProjectEnvironment {
        func tool(_ dir: String, _ name: String, script: Bool = false) throws {
            try write("\(dir)/\(host.candidates(name, script: script)[0])", "")
        }
        try write("sdk/platforms/android-34/android.jar", "")
        try write("sdk/platforms/android-35/android.jar", "")
        try write("sdk/build-tools/36.0/aapt2", "")
        try write("sdk/build-tools/36.0-rc1/aapt2", "")
        for name in ["aapt2", "d8", "zipalign", "apksigner"] {
            try tool("sdk/build-tools/35.0.2", name, script: ["apksigner", "d8"].contains(name))
        }
        try tool("sdk/platform-tools", "adb")
        try write("sdk/ndk/9.1/unused", "")
        let bin = "sdk/ndk/28.1/toolchains/llvm/prebuilt/\(host.ndkTags[0])/bin"
        for name in ["llvm-ar", "llvm-nm", "llvm-readelf"] { try tool(bin, name) }
        for abi in AndroidABI.allCases {
            for api in [23, 25, 29] {
                let name = "\(abi.clangPrefix)\(api)-clang"
                if host == .windows { try write("\(bin)/\(name).cmd", "") }
                try tool(bin, name)
            }
        }
        try tool("java/bin", "keytool")
        try tool("java/bin", "javac")
        if kotlin {
            try tool("kotlin/libexec/bin", "kotlinc", script: true)
            try write("kotlin/libexec/lib/kotlin-stdlib.jar", "")
        }
        return ProjectEnvironment(directory: directory, environment: [
            "ANDROID_HOME": url("sdk").path, "JAVA_HOME": url("java").path, "KOTLIN_HOME": url("kotlin").path,
        ], write: { _ in }, warn: { _ in }, execute: { _ in throw CLIError("unexpected external tool") })
    }
}

@Suite("Android SDK, Cargo metadata and ELF verification")
struct AndroidToolchainTests {
    @Test(arguments: [AndroidBuildHost.linux, .windows, .macos])
    func discoverNewestCompleteBuildToolsAndCompatibleClang(_ host: AndroidBuildHost) throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        let env = try tmp.androidSystem(host: host)
        let tools = try AndroidToolchain(.init(), host: host, using: env)
        #expect(tools.platformAPI == 35 && tools.buildTools.version == "35.0.2")
        #expect(tools.ndk.lastPathComponent == "28.1")
        #expect(try tools.requireKotlin().stdlib.path.hasSuffix("libexec/lib/kotlin-stdlib.jar"))
        #expect(try tools.requireADB().lastPathComponent == host.candidates("adb")[0])
        #expect(tools.buildTools.d8.lastPathComponent == host.candidates("d8", script: true)[0])
        #expect(try tools.requireJavaCompiler().lastPathComponent == host.candidates("javac")[0])
        for abi in AndroidABI.allCases {
            for (requested, actual): (UInt32, UInt32) in [(21, 23), (25, 25), (28, 25), (31, 29)] {
                let pick = try tools.tools(for: abi, minSDK: requested)
                #expect(pick.api == actual)
                #expect(pick.clang.lastPathComponent == abi.clangPrefix + "\(actual)-clang" + (host == .windows ? ".cmd" : ""))
            }
        }
        let cls = tmp.url("Java Classes")
        let java = tools.javaArguments(classes: cls, stdlib: tools.kotlinStdlib, swiftHost: false)
        #expect(java[5] == [tools.androidJar.path, cls.path, tools.kotlinStdlib?.path ?? ""].joined(separator: host.pathSeparator))
        #expect(try AndroidToolchain(.init(compileSDK: 34), host: host, using: env).platformAPI == 34)
        #expect(throws: CLIError.self) { try AndroidToolchain(.init(compileSDK: 33), host: host, using: env) }
        try FileManager.default.removeItem(at: tmp.url("kotlin/libexec/lib/kotlin-stdlib.jar"))
        let incomplete = try AndroidToolchain(.init(), host: host, using: env)
        #expect(throws: CLIError.self) { try incomplete.requireKotlin() }
    }

    @Test func versionOrderingAndWindowsArguments() throws {
        #expect(AndroidToolchain.older("9.20", "10"))
        #expect(AndroidToolchain.older("35.0-rc1", "35.0.0"))
        #expect(!AndroidToolchain.older("35", "35.0"))
        let invocation = try ProjectEnvironment.androidBatch("C:\\Build tools\\d8.bat", ["--lib", "C:\\Try A\\android.jar"])
        #expect(invocation.arguments.suffix(3) == ["%RUNE_ANDROID_BATCH_ARG_0%", "%RUNE_ANDROID_BATCH_ARG_1%", "%RUNE_ANDROID_BATCH_ARG_2%"])
        #expect(invocation.environment["RUNE_ANDROID_BATCH_ARG_2"] == "\"C:\\Try A\\android.jar\"")
        #expect(throws: CLIError.self) { try ProjectEnvironment.androidBatch("d8", ["bad\npath"]) }
        #expect(throws: CLIError.self) { try ProjectEnvironment.androidBatch("d8", ["a\"echo"]) }
    }

    @Test func metadataSelectsTheApplicationsTransitiveRune() throws {
        let data = Data("""
        {"target_directory":"/work/target","packages":[
          {"name":"rune","id":"stale","manifest_path":"/old/rune/Cargo.toml"},
          {"name":"rune","id":"pinned","manifest_path":"/new/rune/Cargo.toml"},
          {"name":"app","id":"app-pkg","targets":[{"name":"app","kind":["bin"]},{"name":"my-app","kind":["lib","cdylib"]}]}
        ],"resolve":{"nodes":[{"id":"app-pkg","dependencies":["mid"]},{"id":"mid","dependencies":["app-pkg","pinned"]}]}}
        """.utf8)
        let result = try AndroidCargoMetadata(data, package: "app", resolveHost: true)
        #expect(result.library == "my_app")
        #expect(result.targetDirectory.path.hasSuffix("work/target"))
        #expect(result.hostSources?.path.hasSuffix("new/rune/android/src/main/java/dev/rune") == true)
        #expect(try AndroidCargoMetadata(data, package: "app", resolveHost: false).hostSources == nil)
        #expect(throws: CLIError.self) { try AndroidCargoMetadata(data, package: "none", resolveHost: true) }
        let bin = Data(#"{"target_directory":"/build","packages":[{"name":"app","targets":[{"name":"app","kind":["bin"]}]}]}"#.utf8)
        #expect(throws: CLIError.self) { try AndroidCargoMetadata(bin, package: "app", resolveHost: false) }
    }

    @Test func nativeAuditFollowsCyclesAndIgnoresWeakUndeclaredSymbols() throws {
        let so = URL(fileURLWithPath: "/libapp.so")
        let definitions = ["libapp.so": "000 T JNI_OnLoad\n000 T local", "liba.so": "000 W WeakDef@@LIB",
                           "libb.so": "000 T found@LIBC\n000 V data"]
        var visited = [String]()
        let report = try AndroidELF.inspect(so, required: ["JNI_OnLoad", "MissingExport"]) { file, defined in
            if defined { return definitions[file.lastPathComponent] ?? "" }
            return "U found@LIBC\n U local\n U WeakDef\n000 U missing\n w optional\n v weak_data"
        } readelf: { file in
            let names = file.lastPathComponent == "liba.so" ? ["libb.so", "liba.so", "libbad.so"] : ["liba.so", "liba.so"]
            return names.map { "0x0001 (NEEDED) Shared library: [\($0)]" }.joined(separator: "\n")
        } resolve: { name in
            visited.append(name)
            if name == "libbad.so" { return nil }
            return AndroidELF.Dependency(file: URL(fileURLWithPath: "/" + name), bundle: name == "libb.so")
        }
        #expect(visited == ["liba.so", "libb.so", "libbad.so"])
        #expect(report.runtime.map(\.lastPathComponent) == ["libb.so"])
        #expect(report.undefinedCount == 3 && report.resolvedLibraries == 2)
        #expect(report.errors == ["required exported symbol missing from libapp.so: MissingExport",
                                  "DT_NEEDED library not found in NDK sysroot: libbad.so",
                                  "unresolved strong undefined symbol in libapp.so: missing"])
    }

    @Test func universalSplitAndDeviceMatching() throws {
        let directory = URL(fileURLWithPath: "/work")
        let abis: [AndroidABI] = [.arm64, .armv7, .x86_64, .x86]
        #expect(abis.map(\.rustTarget) == ["aarch64-linux-android", "armv7-linux-androideabi", "x86_64-linux-android", "i686-linux-android"])
        #expect(AndroidABI.armv7.sysrootTriple == "arm-linux-androideabi")
        #expect(AndroidABI.armv7.swiftTriple(24) == "armv7-unknown-linux-android24")
        #expect(AndroidABI.armv7.clangPrefix == "armv7a-linux-androideabi")
        let all = AndroidAPK.plan(package: "demo", abis: abis, split: false, work: directory, out: directory)
        #expect(all.map(\.label) == ["universal"])
        #expect(try AndroidAPK.choose(all, device: nil).abis == abis)
        let split = AndroidAPK.plan(package: "demo", abis: [.arm64, .x86], split: true, work: directory, out: directory)
        #expect(try AndroidAPK.choose(split, device: .x86).output.lastPathComponent == "demo-x86.apk")
        #expect(throws: CLIError.self) { try AndroidAPK.choose(split, device: .x86_64) }
        #expect(throws: CLIError.self) { try AndroidAPK.choose(split, device: nil) }
        #expect(AndroidSigning.align(all[0]).prefix(4) == ["-f", "-P", "16", "4"])
    }
}
