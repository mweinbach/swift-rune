import Foundation
import Testing
@testable import RuneCLI

@Suite("Android CLI configuration, manifests and host arguments")
struct AndroidCLITests {
    @Test func parsingSeparatesRunOptionsAndKeepsABIOrder() throws {
        let cmd = try AndroidCommand(["run", "--package=app", "--manifest-path", "demo/Cargo.toml", "--release",
                                      "--abi", "arm64-v8a,x86", "--abi=arm64-v8a,x86_64", "--split-per-abi",
                                      "-F", "camera,extra", "--no-default-features", "--min-sdk", "26",
                                      "--compile-sdk=35", "--source", "src", "--source=extra",
                                      "--require-symbol", "launch", "--keystore-pass=store", "-o", "apks",
                                      "-s", "serial", "--activity", ".UI", "--inspect-socket=[::1]:9222", "--dry-run"])
        #expect(cmd.build.abis == [.arm64, .x86, .x86_64])
        #expect(cmd.build.features == ["camera", "extra"])
        #expect(cmd.build.sources == ["src", "extra"])
        #expect(cmd.build.noDefaultFeatures && cmd.build.release && cmd.build.splitPerABI && cmd.build.dryRun)
        #expect(cmd.build.minSDK == 26 && cmd.build.compileSDK == 35)
        #expect(cmd.build.outDir == "apks" && cmd.build.storePass == "store")
        #expect(cmd.build.requireSymbols == ["launch"])
        #expect(cmd.launch == .init(serial: "serial", activity: ".UI", inspectSocket: "[::1]:9222"))
        #expect(throws: CLIHelpRequested.self) { try AndroidCommand(["build", "--help"]) }
        for terms in [["build", "--serial", "x"], ["build", "--no-launch"], ["run", "--dry-run=yes"],
                      ["run", "--min-sdk=0"], ["build", "--compile-sdk=a"], ["build", "--abi=arm64"],
                      ["run", "--abi=,"], ["prepare"], ["build", "--abi"]] {
            #expect(throws: CLIError.self) { try AndroidCommand(terms) }
        }
    }

    @Test func androidConfigurationPrecedence() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("app/Cargo.toml", """
        [package]
        name = "my-mobile"
        version = "0.1.0"
        [package.metadata.rune.android]
        abis = ["arm64-v8a", "x86_64"]
        min_sdk = 28
        features = ["meta"]
        manifest = "android/App.xml"
        sources = ["android/kotlin"]
        keystore = "meta.jks"
        key_alias = "meta-alias"
        """)
        try tmp.write("app/res/values/strings.xml", "")
        var env = ProjectEnvironment(directory: tmp.directory, environment: [:])
        let base = AndroidBuildArgs(manifestPath: "app/Cargo.toml")
        let first = try AndroidConfiguration(base, using: env)
        #expect(first.package == "my-mobile" && first.options.abis == [.arm64, .x86_64])
        #expect(first.explicitABIs && !first.explicitResources)
        #expect(first.options.minSDK == 28 && first.options.keyAlias == "meta-alias")
        #expect(first.resources?.path == tmp.url("app/res").path)
        #expect(first.manifest.path == tmp.url("app/android/App.xml").path)
        #expect(first.options.requireSymbols == ["JNI_OnLoad"])

        try tmp.write("app/rune.toml", """
        [android]
        min_sdk = 29
        split_per_abi = true
        key_alias = "toml-alias"
        out_dir = "publish"
        """)
        #expect(try AndroidConfiguration(base, using: env).options.keyAlias == "toml-alias")
        env.environment = ["RUNE_ANDROID_KEYSTORE": "env.jks", "RUNE_ANDROID_STORE_PASS": "store",
                           "RUNE_ANDROID_KEY_ALIAS": "env-alias"]
        var cli = base
        cli.features = ["meta", "extra"]
        cli.abis = [.x86]
        cli.keyAlias = "cli-alias"
        cli.sources = ["custom"]
        let merged = try AndroidConfiguration(cli, using: env).options
        #expect(merged.abis == [.x86] && merged.splitPerABI)
        #expect(merged.features == ["meta", "extra"])
        #expect(merged.sources == [tmp.url("app/android/kotlin").path, tmp.url("custom").path])
        #expect(merged.minSDK == 29 && merged.keyAlias == "cli-alias")
        #expect(merged.keystore == tmp.url("env.jks").path && merged.storePass == "store")
        #expect(merged.outDir == tmp.url("app/publish").path)
        try tmp.write("app/rune.toml", "[android]\nmin_sdk = 0\n")
        #expect(throws: CLIError.self) { try AndroidConfiguration(base, using: env) }
    }

    @Test func virtualWorkspaceAndManifestResolution() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("Cargo.toml", "[workspace]\nmembers = [\"apps/*\"]\n")
        try tmp.write("apps/one/Cargo.toml", "[package]\nname = \"first\"\n")
        try tmp.write("apps/two/Cargo.toml", "[package]\nname = \"second\"\n")
        let env = ProjectEnvironment(directory: tmp.directory, environment: [:])
        #expect(throws: CLIError.self) { try AndroidConfiguration(.init(), using: env) }
        let selected = try AndroidConfiguration(.init(package: "second"), using: env)
        #expect(selected.project.manifest.path == tmp.url("apps/two/Cargo.toml").path)
        #expect(selected.manifest.path == tmp.url("apps/two/AndroidManifest.xml").path)
        #expect(!selected.explicitABIs && selected.options.abis == [.x86_64])
        try tmp.write("rune.toml", "[android]\npackage = \"first\"\n")
        #expect(try AndroidConfiguration(.init(), using: env).project.directory.path == tmp.url("apps/one").path)
        for name in ["../other", ".","..", "lib/file", "C:\\drive", "-bad"] {
            #expect(throws: CLIError.self) { try AndroidConfiguration.validateStem(name, label: "package") }
        }
    }

    @Test func manifestIgnoresCommentsAndSelectsLauncher() throws {
        let manifest = try AndroidManifest(xml: """
        <manifest xmlns:android="http://schemas.android.com/apk/res/android" package="dev.demo">
          <!-- <uses-sdk android:minSdkVersion="27"/> -->
          <uses-sdk android:minSdkVersion="25"/>
          <application>
            <activity android:name="First"/>
            <activity android:name=".Launcher">
              <meta-data android:name="android.app.lib_name" android:value="DemoNative"/>
              <intent-filter>
                <category android:name="android.intent.category.LAUNCHER"/>
                <action android:name="android.intent.action.MAIN"/>
              </intent-filter>
            </activity>
          </application>
        </manifest>
        """)
        #expect(manifest.package == "dev.demo" && manifest.minSDK == 25)
        #expect(manifest.nativeLibrary == "DemoNative" && manifest.launcherActivity == "dev.demo.Launcher")
        #expect(AndroidManifest.resolveActivity("Launch", package: manifest.package) == "dev.demo.Launch")
        #expect(AndroidManifest.resolveActivity("app.UI", package: manifest.package) == "app.UI")
        for xml in ["<manifest/>", "<manifest package='bad.id!'></manifest>", "<manifest package='pkg.good'>"] {
            #expect(throws: CLIError.self) { try AndroidManifest(xml: xml) }
        }
    }

    @Test func adbValidatesAndQuotesDeviceShellParameters() throws {
        var args = AndroidRunArgs(serial: "emulator-5554", inspectSocket: "[::1]:9222")
        let launch = try args.launch(package: "org.demo", activity: "org.demo.Main$Child")
        #expect(launch == ["-s", "emulator-5554", "shell", "am", "start", "-n", "'org.demo/org.demo.Main$Child'",
                           "--es", "dev.rune.INSPECT_SOCKET", "'[::1]:9222'"])
        #expect(throws: CLIError.self) { try args.launch(package: "org.bad id", activity: ".UI") }
        #expect(throws: CLIError.self) { try args.launch(package: "org.demo", activity: ".UI|echo") }
        for socket in ["", "-n", "@name", "a b", "$(echo)", "bad'input", "x\ny"] {
            args.inspectSocket = socket
            #expect(throws: CLIError.self) { try args.launch(package: "org.demo", activity: ".UI") }
        }
        let apk = URL(fileURLWithPath: "/build dir/app.apk")
        #expect(args.install(apk) == ["-s", "emulator-5554", "install", "-r", apk.path])
    }

    @Test func debugReleaseAndCredentialValidation() throws {
        let target = URL(fileURLWithPath: "/build")
        let debug = try AndroidSigning(.init(), target: target)
        #expect(debug.debug && debug.keystore.path.hasSuffix("android/debug.keystore"))
        #expect(debug.generateDebugKey.contains("androiddebugkey"))
        var options = AndroidBuildArgs(storePass: "store secret")
        #expect(throws: CLIError.self) { try AndroidSigning(options, target: target) }
        options.keystore = "/tmp/key"
        #expect(throws: CLIError.self) { try AndroidSigning(options, target: target) }
        options.keyAlias = "release"
        let sign = try AndroidSigning(options, target: target).sign(aligned: target, output: target)
        #expect(!sign.arguments.joined().contains("store secret"))
        #expect(sign.environment["RUNE_APKSIGNER_KEY_PASS"] == "store secret")
        #expect(sign.arguments.contains("env:RUNE_APKSIGNER_KS_PASS"))
        options.keyPass = "key secret"
        #expect(try AndroidSigning(options, target: target).sign(aligned: target, output: target)
            .environment["RUNE_APKSIGNER_KEY_PASS"] == "key secret")
        let oldTool = ProjectOutput(status: 1, output: "zip alignment utility", diagnostic: "unknown option -P")
        #expect(AndroidSigning.alignmentError(oldTool, version: "32.1").message.contains("35.0.0"))
    }
}
