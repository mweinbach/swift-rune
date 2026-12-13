import Foundation

enum AndroidABI: String, CaseIterable, Equatable {
    case arm64 = "arm64-v8a", armv7 = "armeabi-v7a", x86_64, x86

    static func parse(_ value: String) throws -> Self {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let abi = Self(rawValue: name) else {
            throw CLIError.usage("unsupported Android ABI '\(name)', expected arm64-v8a, armeabi-v7a, x86_64 or x86")
        }
        return abi
    }

    var rustTarget: String {
        switch self {
        case .arm64: "aarch64-linux-android"
        case .armv7: "armv7-linux-androideabi"
        case .x86_64: "x86_64-linux-android"
        case .x86: "i686-linux-android"
        }
    }
    var clangPrefix: String { self == .armv7 ? "armv7a-linux-androideabi" : rustTarget }
    var sysrootTriple: String { self == .armv7 ? "arm-linux-androideabi" : rustTarget }
    var ccSuffix: String { rustTarget.replacingOccurrences(of: "-", with: "_") }
    var cargoSuffix: String { ccSuffix.uppercased() }
}

enum AndroidBuildHost: String {
    case linux, macos, windows

    static func current() throws -> Self {
        #if os(Linux)
        return .linux
        #elseif os(macOS)
        return .macos
        #elseif os(Windows)
        return .windows
        #else
        throw CLIError("unsupported host OS for `rune android`")
        #endif
    }

    var ndkTags: [String] {
        switch self {
        case .linux: ["linux-x86_64"]
        case .macos: ["darwin-x86_64", "darwin-aarch64"]
        case .windows: ["windows-x86_64"]
        }
    }

    var pathSeparator: String { self == .windows ? ";" : ":" }

    func candidates(_ base: String, script: Bool = false) -> [String] {
        guard self == .windows else { return [base] }
        return (script ? [".bat", ".cmd", ".exe", ""] : [".exe", ""]).map { base + $0 }
    }

    func clangVersion(_ file: String, prefix: String) -> (api: UInt32, rank: Int)? {
        guard file.hasPrefix(prefix) else { return nil }
        let suffixes = self == .windows ? ["-clang.cmd", "-clang.exe", "-clang.bat", "-clang"] : ["-clang"]
        for (rank, suffix) in suffixes.enumerated() where file.hasSuffix(suffix) {
            let digits = file.dropFirst(prefix.count).dropLast(suffix.count)
            guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
                  let api = UInt32(digits) else { return nil }
            return (api, rank)
        }
        return nil
    }
}

struct AndroidBuildArgs: Equatable {
    var manifestPath: String?
    var package: String?
    var features: [String] = []
    var noDefaultFeatures = false
    var release = false
    var abis: [AndroidABI] = []
    var splitPerABI = false
    var androidManifest: String?
    var res: String?
    var sources: [String] = []
    var runeKotlinDir: String?
    var minSDK: UInt32?
    var compileSDK: UInt32?
    var sdk: String?
    var ndk: String?
    var swiftSDK: String?
    var targetDir: String?
    var outDir: String?
    var libName: String?
    var keystore: String?
    var storePass: String?
    var keyAlias: String?
    var keyPass: String?
    var requireSymbols: [String] = []
    var skipSOCheck = false
    var dryRun = false
}

struct AndroidRunArgs: Equatable {
    var serial: String?
    var activity: String?
    var inspectSocket: String?
    var noLaunch = false
}

struct AndroidCommand: Equatable {
    var build = AndroidBuildArgs()
    var launch: AndroidRunArgs?

    init(_ values: [String]) throws {
        var args = Arguments(values)
        guard let sub = args.take(), sub != "--help", sub != "-h" else { throw CLIHelpRequested() }
        guard sub == "run" || sub == "build" else {
            throw CLIError.usage("unknown `rune android` subcommand '\(sub)', expected `build` or `run`")
        }
        let run = sub == "run"
        if run { launch = AndroidRunArgs() }
        while let (flag, inline) = args.next() {
            func value() throws -> String { try args.value(flag, inline) }
            func enable() throws -> Bool {
                guard inline == nil else { throw CLIError.usage("\(flag) does not take a value") }
                return true
            }
            func apiLevel() throws -> UInt32 {
                let raw = try value()
                guard let api = UInt32(raw.trimmingCharacters(in: .whitespacesAndNewlines)), api > 0 else {
                    throw CLIError.usage("invalid \(flag) '\(raw)', expected positive integer")
                }
                return api
            }
            switch flag {
            case "-h", "--help": throw CLIHelpRequested()
            case "--manifest-path": build.manifestPath = try value()
            case "-p", "--package": build.package = try value()
            case "-F", "--features": build.features += Arguments.list(try value())
            case "--no-default-features": build.noDefaultFeatures = try enable()
            case "--release": build.release = try enable()
            case "--abi":
                let items = Arguments.list(try value())
                guard !items.isEmpty else { throw CLIError.usage("--abi requires at least one ABI value") }
                for abi in try items.map(AndroidABI.parse) where !build.abis.contains(abi) { build.abis.append(abi) }
            case "--split-per-abi": build.splitPerABI = try enable()
            case "--android-manifest": build.androidManifest = try value()
            case "--res": build.res = try value()
            case "--source": build.sources.append(try value())
            case "--rune-kotlin-dir": build.runeKotlinDir = try value()
            case "--min-sdk": build.minSDK = try apiLevel()
            case "--compile-sdk": build.compileSDK = try apiLevel()
            case "--sdk": build.sdk = try value()
            case "--ndk": build.ndk = try value()
            case "--swift-sdk": build.swiftSDK = try value()
            case "--target-dir": build.targetDir = try value()
            case "-o", "--out-dir": build.outDir = try value()
            case "--lib-name": build.libName = try value()
            case "--keystore": build.keystore = try value()
            case "--store-pass", "--keystore-pass": build.storePass = try value()
            case "--key-alias": build.keyAlias = try value()
            case "--key-pass": build.keyPass = try value()
            case "--require-symbol":
                let symbol = try value().trimmingCharacters(in: .whitespacesAndNewlines)
                if !symbol.isEmpty { build.requireSymbols.append(symbol) }
            case "--skip-so-check": build.skipSOCheck = try enable()
            case "--dry-run": build.dryRun = try enable()
            case "-s" where run, "--serial" where run: launch?.serial = try value()
            case "--activity" where run: launch?.activity = try value()
            case "--inspect-socket" where run: launch?.inspectSocket = try value()
            case "--no-launch" where run: launch?.noLaunch = try enable()
            default: throw CLIError.usage("unknown argument for `rune android \(sub)`: \(flag)")
            }
        }
    }
}

extension AndroidCommand {
    static let help = """
    Build, sign, install and run Android APKs for Rune apps

    Usage
      rune android build [options]
      rune android run [options]

    Build options shared by build and run
      --manifest-path <file>       Package.swift or Cargo.toml, discovered by default
      -p, --package <name>         Swift dynamic library product or Cargo package
      -F, --features <a,b>         Extra Cargo features, repeatable
      --no-default-features        Disable default Cargo features or SwiftPM traits
      --release                    Build native libraries in release mode
      --abi <abi>                  arm64-v8a, armeabi-v7a, x86_64 or x86, repeatable or comma-separated
      --split-per-abi              Produce separate APKs for the requested ABIs
      --android-manifest <file>    Override AndroidManifest.xml
      --res <dir>                  Compile resources in this directory with aapt2
      --source <path>              Add Kotlin or Java sources, repeatable
      --rune-kotlin-dir <dir>      Override Rune host source directory
      --min-sdk <api>              Minimum API, defaults to the manifest value or 26
      --compile-sdk <api>          Platform to use under ANDROID_HOME/platforms
      --sdk <dir>                  Android SDK, also ANDROID_HOME or ANDROID_SDK_ROOT
      --ndk <dir>                  Android NDK, also ANDROID_NDK_LATEST_HOME or ANDROID_NDK_HOME
      --swift-sdk <path>           Android Swift SDK artifact bundle, also RUNE_SWIFT_SDK
      --target-dir <dir>           Override the native build directory
      -o, --out-dir <dir>          Write APKs here
      --lib-name <stem>            Native library name without lib prefix or .so suffix
      --keystore <file>            Signing keystore, also RUNE_ANDROID_KEYSTORE
      --store-pass <pass>          Keystore password, preferably set RUNE_ANDROID_STORE_PASS
      --key-alias <alias>          Signing key, also RUNE_ANDROID_KEY_ALIAS
      --key-pass <pass>            RUNE_ANDROID_KEY_PASS, defaults to the store password
      --require-symbol <sym>       Additional required exported symbol, repeatable
      --skip-so-check              Skip .so symbol and DT_NEEDED verification
      --dry-run                    Resolve and print the build plan without creating APKs
      -h, --help                   Show help

    Run options
      -s, --serial <id>            Target adb device or emulator
      --activity <name>            Launch activity, defaults to the manifest launcher or dev.rune.RuneActivity
      --inspect-socket <addr>      Set dev.rune.INSPECT_SOCKET on launch
      --no-launch                  Install with adb install -r and stop there

    Set defaults under [package.metadata.rune.android] in Cargo.toml or [android] in rune.toml.
    Command-line options override environment variables, rune.toml and Cargo metadata in that order.
    """
}
