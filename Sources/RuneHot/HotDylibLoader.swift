import Foundation
import Rune
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows) && canImport(WinSDK)
import WinSDK
#endif

// MARK: - Dynamic Library Loader (dlopen / dlsym, Never dlclose Swift Images)

/// Loads monotonically versioned Swift hot-reload `.dylib`/`.so`/`.dll` plugins using
/// `RTLD_NOW | RTLD_LOCAL` and retains handles for the dev session (never calling `dlclose()`,
/// which is unsafe for images registering Swift type metadata / protocol conformances).
public final class HotDylibLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var loadedHandles: [UnsafeMutableRawPointer] = []
    private var loadedPaths: [URL] = []

    public init() {}

    public var loadedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return loadedHandles.count
    }

    public var history: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return loadedPaths
    }

    /// Loads a versioned plugin dynamic library at `url` and invokes `symbol` (`rune_hot_create_plugin`).
    public func loadPlugin(
        at url: URL,
        symbol: String = HotPluginABI.entrySymbol
    ) -> Result<any HotViewPlugin, HotBuildError> {
        switch loadRawPointer(at: url, symbol: symbol) {
        case .failure(let err):
            return .failure(err)
        case .success(let raw):
            guard let plugin = HotPluginABI.adopt(raw) else {
                return .failure(HotBuildError(
                    source: "swift",
                    file: url.path,
                    message: "Factory symbol '\(symbol)' did not return a HotViewPlugin (verify single RuneDynamicRuntime linkage)"
                ))
            }
            return .success(plugin)
        }
    }

    /// Loads a typed zero-copy `TypedHotViewPlugin<State>` from a versioned plugin dynamic library.
    public func loadTypedPlugin<State>(
        at url: URL,
        as _: State.Type = State.self,
        symbol: String = HotPluginABI.typedEntrySymbol
    ) -> Result<TypedHotViewPlugin<State>, HotBuildError> {
        switch loadRawPointer(at: url, symbol: symbol) {
        case .failure(let err):
            return .failure(err)
        case .success(let raw):
            guard let plugin = HotPluginABI.adoptTyped(raw, as: State.self) else {
                return .failure(HotBuildError(
                    source: "swift",
                    file: url.path,
                    message: "Factory symbol '\(symbol)' did not return TypedHotViewPlugin<\(State.self)>"
                ))
            }
            return .success(plugin)
        }
    }

    private func loadRawPointer(at url: URL, symbol: String) -> Result<UnsafeMutableRawPointer, HotBuildError> {
        let absPath = url.standardizedFileURL.path
        #if os(WASI)
        return .failure(HotBuildError(source: "swift", file: absPath, message: "dlopen is not supported on WASI"))
        #elseif os(Windows) && canImport(WinSDK)
        let wide = absPath.utf16 + [0]
        guard let handle = wide.withUnsafeBufferPointer({ LoadLibraryW($0.baseAddress) }) else {
            return .failure(HotBuildError(source: "swift", file: absPath, message: "LoadLibraryW failed (error \(GetLastError()))"))
        }
        guard let fnPtr = GetProcAddress(handle, symbol) else {
            return .failure(HotBuildError(source: "swift", file: absPath, message: "Symbol '\(symbol)' not found in \(url.lastPathComponent)"))
        }
        typealias FactoryFn = @convention(c) () -> UnsafeMutableRawPointer?
        let factory = unsafeBitCast(fnPtr, to: FactoryFn.self)
        guard let raw = factory() else {
            return .failure(HotBuildError(source: "swift", file: absPath, message: "Factory '\(symbol)' returned null"))
        }
        lock.lock()
        loadedHandles.append(UnsafeMutableRawPointer(handle))
        loadedPaths.append(url)
        lock.unlock()
        return .success(raw)
        #else
        guard let handle = dlopen(absPath, RTLD_NOW | RTLD_LOCAL) else {
            let errStr = dlerror().map { String(cString: $0) } ?? "unknown dlopen failure"
            return .failure(HotBuildError(source: "swift", file: absPath, message: "dlopen failed: \(errStr)"))
        }
        guard let sym = dlsym(handle, symbol) else {
            let errStr = dlerror().map { String(cString: $0) } ?? "symbol not found"
            return .failure(HotBuildError(source: "swift", file: absPath, message: "dlsym('\(symbol)') failed: \(errStr)"))
        }
        typealias FactoryFn = @convention(c) () -> UnsafeMutableRawPointer?
        let factory = unsafeBitCast(sym, to: FactoryFn.self)
        guard let raw = factory() else {
            return .failure(HotBuildError(source: "swift", file: absPath, message: "Factory '\(symbol)' returned null"))
        }
        lock.lock()
        loadedHandles.append(handle)
        loadedPaths.append(url)
        lock.unlock()
        return .success(raw)
        #endif
    }

    /// Removes stale generated hot `.dylib`/`.so`/`.dll` artifacts from a cache directory on session start.
    public static func cleanupStaleArtifacts(in cacheDirectory: URL) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for file in entries {
            let ext = file.pathExtension.lowercased()
            if ext == "dylib" || ext == "so" || ext == "dll" || ext == "tmp" {
                try? fm.removeItem(at: file)
            }
        }
    }
}

// MARK: - Direct swiftc Incremental Plugin Compiler

/// Compiles leaf Swift view/story `.swift` files directly into monotonically versioned `.dylib`
/// artifacts linked against `libRuneDynamicRuntime.dylib`, bypassing SwiftPM's full PIF graph.
public final class HotDylibCompiler: @unchecked Sendable {
    public struct Config: Sendable, Equatable {
        /// Directory containing `libRuneDynamicRuntime.dylib` and `.swiftmodule`s (`swift build --show-bin-path`).
        public var binPath: URL
        /// Optional package root for locating C module maps (`Sources/CRuneGL/include`, etc.).
        public var packageRoot: URL?
        /// Cache directory where versioned `Hot_<gen>.dylib` files are emitted.
        public var cacheDir: URL
        /// Swift module name for the compiled plugin.
        public var moduleName: String
        /// Extra `-I` search paths or Swift compiler flags.
        public var extraSwiftFlags: [String]
        /// Path to `swiftc` (defaults to `xcrun swiftc` on macOS or `/usr/bin/env swiftc`).
        public var swiftcPath: String?

        public init(
            binPath: URL,
            packageRoot: URL? = nil,
            cacheDir: URL? = nil,
            moduleName: String = "RuneHotPlugin",
            extraSwiftFlags: [String] = [],
            swiftcPath: String? = nil
        ) {
            self.binPath = binPath.standardizedFileURL
            self.packageRoot = packageRoot?.standardizedFileURL
            self.cacheDir = (cacheDir ?? binPath.appendingPathComponent("rune-hot-cache", isDirectory: true)).standardizedFileURL
            self.moduleName = moduleName
            self.extraSwiftFlags = extraSwiftFlags
            self.swiftcPath = swiftcPath
        }
    }

    public struct CompileFailure: Error, Sendable, Equatable {
        public let errors: [HotBuildError]
        public init(_ errors: [HotBuildError]) { self.errors = errors }
    }

    public struct CompileOutput: Sendable, Equatable {
        public let dylibURL: URL
        public let generation: UInt64
        public let elapsedMs: Double
        public let warnings: String
    }

    public let config: Config
    private let lock = NSLock()
    private var generationCounter: UInt64 = 0

    public init(config: Config) {
        self.config = config
    }

    /// Returns the expected shared runtime library filename for the current OS.
    public static var dynamicRuntimeLibraryName: String {
        #if os(macOS)
        return "libRuneDynamicRuntime.dylib"
        #elseif os(Windows)
        return "RuneDynamicRuntime.dll"
        #else
        return "libRuneDynamicRuntime.so"
        #endif
    }

    /// Returns the expected dynamic library extension for the current OS.
    public static var dynamicLibraryExtension: String {
        #if os(macOS)
        return "dylib"
        #elseif os(Windows)
        return "dll"
        #else
        return "so"
        #endif
    }

    /// Resolves `libRuneDynamicRuntime.dylib` inside `binPath` (or `PackageFrameworks`).
    public static func locateDynamicRuntime(in binPath: URL) -> URL? {
        let candidates = [
            binPath.appendingPathComponent(dynamicRuntimeLibraryName),
            binPath.appendingPathComponent("PackageFrameworks/\(dynamicRuntimeLibraryName)"),
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    /// Compiles `sourceFiles` into a fresh monotonically numbered `.dylib` via temp file + atomic rename
    /// (preventing Apple Silicon code-signature invalidation and dyld path caching).
    public func compile(sourceFiles: [URL]) -> Result<CompileOutput, CompileFailure> {
        #if !(os(macOS) || os(Linux) || os(Windows))
        // `Foundation.Process` only exists on desktop platforms (iOS/tvOS/watchOS/visionOS/WASI).
        return .failure(CompileFailure([HotBuildError(source: "swift", message: "Direct swiftc compilation unavailable on this platform")]))
        #else
        guard !sourceFiles.isEmpty else {
            return .failure(CompileFailure([HotBuildError(source: "swift", message: "No Swift source files supplied")]))
        }

        let start = Date()
        let gen: UInt64 = lock.withLock {
            generationCounter &+= 1
            return generationCounter
        }

        do {
            try FileManager.default.createDirectory(at: config.cacheDir, withIntermediateDirectories: true)
        } catch {
            return .failure(CompileFailure([HotBuildError(source: "swift", file: config.cacheDir.path, message: error.localizedDescription)]))
        }

        let ext = Self.dynamicLibraryExtension
        let finalName = "\(config.moduleName)_gen\(gen).\(ext)"
        let tempName = "\(config.moduleName)_gen\(gen).tmp.\(ext)"
        let tempURL = config.cacheDir.appendingPathComponent(tempName)
        let finalURL = config.cacheDir.appendingPathComponent(finalName)

        let binDir = config.binPath.path
        let modulesDir = config.binPath.appendingPathComponent("Modules").path
        var args: [String] = []
        let executable: String
        if let custom = config.swiftcPath {
            executable = custom
        } else {
            #if os(macOS)
            executable = "/usr/bin/xcrun"
            args.append("swiftc")
            #else
            executable = "/usr/bin/env"
            args.append("swiftc")
            #endif
        }

        args.append(contentsOf: [
            "-emit-library",
            "-swift-version", "6",
            "-Onone",
            "-module-name", "\(config.moduleName)_gen\(gen)",
            "-I", binDir,
            "-I", modulesDir,
            "-L", binDir,
            "-lRuneDynamicRuntime",
        ])

        #if os(macOS)
        args.append(contentsOf: [
            "-Xlinker", "-rpath", "-Xlinker", binDir,
            "-Xlinker", "-install_name", "-Xlinker", "@rpath/\(finalName)",
        ])
        #elseif os(Linux)
        args.append(contentsOf: [
            "-Xlinker", "-rpath", "-Xlinker", binDir,
        ])
        #endif

        // Include C module map include dirs if packageRoot is known (needed when importing Rune headers transitively).
        if let root = config.packageRoot {
            let cIncludes = [
                "Sources/CRuneGL/include",
                "Sources/CRuneOffscreenGL/include",
                "Sources/CRuneDesktopText/include",
                "Sources/CRuneNotify/include",
            ]
            for rel in cIncludes {
                let incPath = root.appendingPathComponent(rel).path
                if FileManager.default.fileExists(atPath: incPath) {
                    args.append(contentsOf: ["-Xcc", "-I\(incPath)"])
                }
            }
            let genMaps = root.appendingPathComponent(".build/out/Intermediates.noindex/GeneratedModuleMaps")
            if let maps = try? FileManager.default.contentsOfDirectory(at: genMaps, includingPropertiesForKeys: nil) {
                for m in maps where m.pathExtension == "modulemap" {
                    args.append(contentsOf: ["-Xcc", "-fmodule-map-file=\(m.path)"])
                }
            }
        }

        args.append(contentsOf: config.extraSwiftFlags)
        args.append(contentsOf: ["-o", tempURL.path])
        args.append(contentsOf: sourceFiles.map { $0.standardizedFileURL.path })

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let stderrPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = stdoutPipe

        do {
            try proc.run()
        } catch {
            return .failure(CompileFailure([HotBuildError(source: "swift", message: "Failed to launch swiftc: \(error.localizedDescription)")]))
        }

        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        let stderrText = String(decoding: errData, as: UTF8.self)
        let stdoutText = String(decoding: outData, as: UTF8.self)

        guard proc.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: tempURL)
            let parsed = Self.parseSwiftErrors(stderrText.isEmpty ? stdoutText : stderrText)
            return .failure(CompileFailure(parsed.isEmpty
                ? [HotBuildError(source: "swift", message: "swiftc exited with status \(proc.terminationStatus)\n\(stderrText)")]
                : parsed))
        }

        do {
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try FileManager.default.removeItem(at: finalURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return .failure(CompileFailure([HotBuildError(source: "swift", file: finalURL.path, message: "Atomic rename failed: \(error.localizedDescription)")]))
        }

        let elapsed = Date().timeIntervalSince(start) * 1000.0
        return .success(CompileOutput(
            dylibURL: finalURL,
            generation: gen,
            elapsedMs: elapsed,
            warnings: stderrText
        ))
        #endif
    }

    /// Parses Swift compiler stderr lines (`<path>:<line>:<col>: error: <message>`) into structured `HotBuildError`s.
    public static func parseSwiftErrors(_ stderr: String) -> [HotBuildError] {
        var errors: [HotBuildError] = []
        for rawLine in stderr.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let range = line.range(of: ": error: ") else { continue }
            let locPart = String(line[..<range.lowerBound])
            let msgPart = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            let parts = locPart.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count >= 3, let lineNum = Int(parts[parts.count - 2]) {
                let filePath = parts.dropLast(2).joined(separator: ":")
                errors.append(HotBuildError(source: "swift", file: filePath, line: lineNum, message: msgPart))
            } else if parts.count >= 2, let lineNum = Int(parts[parts.count - 1]) {
                let filePath = parts.dropLast().joined(separator: ":")
                errors.append(HotBuildError(source: "swift", file: filePath, line: lineNum, message: msgPart))
            } else {
                errors.append(HotBuildError(source: "swift", file: locPart.isEmpty ? nil : locPart, message: msgPart))
            }
        }
        return errors
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
