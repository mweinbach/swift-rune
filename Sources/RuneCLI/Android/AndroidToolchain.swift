import Foundation

struct AndroidNDKTools {
    let abi: AndroidABI
    let clang: URL
    let api: UInt32
    let ar: URL
}

struct AndroidToolchain {
    let host: AndroidBuildHost
    let sdk, ndk, bin: URL
    let androidJar: URL
    let platformAPI: UInt32
    let buildTools: BuildTools
    let adb, javac, keytool: URL?
    let ar, nm, readelf: URL
    let kotlinc, kotlinStdlib: URL?

    struct BuildTools {
        let version: String
        let aapt2, d8, zipalign, apksigner: URL
    }

    /// Keep SDK discovery independent of the host process so that a supplied
    /// environment (including a Windows PATH) always wins.
    init(_ options: AndroidBuildArgs, host: AndroidBuildHost, using system: ProjectEnvironment) throws {
        self.host = host
        let env = system.environment
        func directory(_ key: String) -> URL? {
            guard let value = env[key], !value.isEmpty else { return nil }
            return system.path(value)
        }
        guard let sdk = options.sdk.map({ system.path($0) }) ?? directory("ANDROID_HOME") ?? directory("ANDROID_SDK_ROOT") else {
            throw CLIError("Android SDK not found, set `ANDROID_HOME` or `ANDROID_SDK_ROOT` or pass `--sdk <dir>`")
        }
        guard sdk.androidDirectory else { throw CLIError("Android SDK directory does not exist: \(sdk.path)") }
        self.sdk = sdk

        let ndks = sdk.appendingPathComponent("ndk")
        guard let ndk = options.ndk.map({ system.path($0) }) ?? directory("ANDROID_NDK_LATEST_HOME")
                ?? directory("ANDROID_NDK_HOME") ?? Self.versions(in: ndks).first else {
            throw CLIError("Android NDK not found under \(ndks.path), set `ANDROID_NDK_LATEST_HOME`, `ANDROID_NDK_HOME` or pass `--ndk <dir>`")
        }
        guard ndk.androidDirectory else { throw CLIError("Android NDK directory does not exist: \(ndk.path)") }
        self.ndk = ndk
        let prebuilt = ndk.appendingPathComponent("toolchains/llvm/prebuilt")
        guard let bin = host.ndkTags.lazy.map({ prebuilt.appendingPathComponent("\($0)/bin") })
            .first(where: \.androidDirectory) else {
            throw CLIError("Android NDK LLVM prebuilt toolchain not found for \(host.rawValue) under \(prebuilt.path) (expected one of: \(host.ndkTags.joined(separator: ", ")))")
        }
        self.bin = bin

        func find(_ name: String, in dirs: [URL], script: Bool = false) -> URL? {
            for dir in dirs {
                for candidate in host.candidates(name, script: script) {
                    let path = dir.appendingPathComponent(candidate)
                    if ProjectEnvironment.isFile(path) { return path }
                }
            }
            return nil
        }
        func llvm(_ name: String) throws -> URL {
            guard let tool = find(name, in: [bin]) else {
                throw CLIError("Android NDK tool `\(name)` not found in \(bin.path)")
            }
            return tool
        }
        ar = try llvm("llvm-ar")
        nm = try llvm("llvm-nm")
        readelf = try llvm("llvm-readelf")

        (platformAPI, androidJar) = try Self.platform(in: sdk, compileSDK: options.compileSDK)
        let tools = sdk.appendingPathComponent("build-tools")
        var newestMissing: String?
        var found: BuildTools?
        for directory in Self.versions(in: tools) {
            let version = directory.lastPathComponent
            let aapt2 = find("aapt2", in: [directory]), d8 = find("d8", in: [directory], script: true)
            let align = find("zipalign", in: [directory]), sign = find("apksigner", in: [directory], script: true)
            if let aapt2, let d8, let align, let sign {
                found = BuildTools(version: version, aapt2: aapt2, d8: d8, zipalign: align, apksigner: sign)
                break
            }
            if newestMissing == nil {
                let missing = [("aapt2", aapt2), ("d8", d8), ("zipalign", align), ("apksigner", sign)]
                    .filter { $0.1 == nil }.map(\.0)
                newestMissing = "Android SDK build-tools \(version) under \(tools.path) is missing required tool(s): \(missing.joined(separator: ", "))"
            }
        }
        guard let found else { throw CLIError(newestMissing ?? "no Android SDK build-tools found under \(tools.path)") }
        buildTools = found

        let path = (env["PATH"] ?? "").components(separatedBy: host.pathSeparator)
            .filter { !$0.isEmpty }.map { system.path($0) }
        adb = find("adb", in: [sdk.appendingPathComponent("platform-tools")] + path)
        let java = (directory("JAVA_HOME").map { [$0.appendingPathComponent("bin")] } ?? []) + path
        javac = find("javac", in: java)
        keytool = find("keytool", in: java)

        // Swift's SurfaceView host is Java-only. Kotlin is required only
        // when packaging the Rust host or compiling custom Kotlin sources.
        let home = directory("KOTLIN_HOME")
        let kotlin = home.map { [$0.appendingPathComponent("bin"), $0.appendingPathComponent("libexec/bin")] } ?? []
        let compiler = find("kotlinc", in: kotlin + path, script: true)
        kotlinc = compiler
        let roots = [home, compiler?.deletingLastPathComponent().deletingLastPathComponent(),
                     compiler?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()]
            .compactMap { $0 }.androidUnique()
        kotlinStdlib = roots.lazy.flatMap { root in
            [root.appendingPathComponent("lib/kotlin-stdlib.jar"), root.appendingPathComponent("libexec/lib/kotlin-stdlib.jar")]
        }.first(where: ProjectEnvironment.isFile)
    }

    private static func platform(in sdk: URL, compileSDK: UInt32?) throws -> (UInt32, URL) {
        let platforms = sdk.appendingPathComponent("platforms")
        if let compileSDK {
            let jar = platforms.appendingPathComponent("android-\(compileSDK)/android.jar")
            guard ProjectEnvironment.isFile(jar) else {
                throw CLIError("Android SDK platform android-\(compileSDK) (`android.jar`) not found under \(platforms.path)")
            }
            return (compileSDK, jar)
        }
        var latest: (UInt32, URL)?
        for directory in (try? FileManager.default.contentsOfDirectory(at: platforms, includingPropertiesForKeys: nil)) ?? [] {
            let name = directory.lastPathComponent
            guard name.hasPrefix("android-"), let api = UInt32(name.dropFirst("android-".count)) else { continue }
            let jar = directory.appendingPathComponent("android.jar")
            if ProjectEnvironment.isFile(jar), latest.map({ $0.0 < api }) ?? true { latest = (api, jar) }
        }
        guard let latest else { throw CLIError("no Android SDK platform (`platforms/android-*/android.jar`) found under \(sdk.path)") }
        return latest
    }

    private static func versions(in root: URL) -> [URL] {
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return children.filter(\.androidDirectory).sorted { older($1.lastPathComponent, $0.lastPathComponent) }
    }

    static func older(_ lhs: String, _ rhs: String) -> Bool {
        let l = lhs.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let r = rhs.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let a = l[0].split(separator: ".", omittingEmptySubsequences: false)
        let b = r[0].split(separator: ".", omittingEmptySubsequences: false)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : "0", y = i < b.count ? b[i] : "0"
            switch (UInt64(x), UInt64(y)) {
            case let (.some(m), .some(n)): if m != n { return m < n }
            case (.some, nil): return false
            case (nil, .some): return true
            case (nil, nil): if x != y { return x < y }
            }
        }
        if l.count != r.count { return l.count > r.count }
        return l.count > 1 && l[1] < r[1]
    }

    /// Prefer an exact wrapper, then the highest compatible API, then
    /// the lowest available API. Prefer .cmd to .exe ties on Windows.
    func tools(for abi: AndroidABI, minSDK: UInt32) throws -> AndroidNDKTools {
        let files = try FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil)
        var best: (api: UInt32, rank: Int, path: URL)?
        for path in files {
            guard let (api, rank) = host.clangVersion(path.lastPathComponent, prefix: abi.clangPrefix),
                  ProjectEnvironment.isFile(path) else { continue }
            if let current = best {
                if api == current.api {
                    if (current.rank, current.path.path) <= (rank, path.path) { continue }
                } else if current.api <= minSDK {
                    if api > minSDK || api < current.api { continue }
                } else if api > current.api { continue }
            }
            best = (api, rank, path)
        }
        guard let best else {
            throw CLIError("Android NDK clang wrapper not found for \(abi.rawValue) (`\(abi.clangPrefix)*-clang`) in \(bin.path)")
        }
        return AndroidNDKTools(abi: abi, clang: best.path, api: best.api, ar: ar)
    }

    func requireADB() throws -> URL {
        guard let adb else { throw CLIError("`adb` not found in \(sdk.path)/platform-tools or PATH (install Android SDK Platform-Tools)") }
        return adb
    }

    func requireJavaCompiler() throws -> URL {
        guard let javac else { throw CLIError("`javac` not found in JAVA_HOME/bin or PATH (install a JDK 11+)") }
        return javac
    }

    func requireKotlin() throws -> (compiler: URL, stdlib: URL) {
        guard let kotlinc else { throw CLIError("`kotlinc` not found in KOTLIN_HOME or PATH (install the Kotlin command-line compiler)") }
        guard let kotlinStdlib else {
            throw CLIError("`kotlin-stdlib.jar` not found for `kotlinc` at \(kotlinc.path), set `KOTLIN_HOME` or install a complete Kotlin compiler distribution")
        }
        return (kotlinc, kotlinStdlib)
    }
}
