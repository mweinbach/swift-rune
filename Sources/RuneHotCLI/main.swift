import Foundation
import Rune
import RuneHot
import RuneRef
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if os(macOS) || os(Linux) || os(Windows)
// MARK: - rune-hot Developer CLI

enum RuneHotCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let cmd = args.first else {
            printUsage()
            exit(0)
        }
        let rest = Array(args.dropFirst())
        switch cmd {
        case "build-runtime":
            runBuildRuntime(rest)
        case "compile":
            runCompile(rest)
        case "run":
            runWatchHost(rest)
        case "test":
            runWatchTests(rest)
        case "diff":
            runVisualDiff(rest)
        case "web":
            runWebDevServer(rest)
        case "-h", "--help", "help":
            printUsage()
        default:
            FileHandle.standardError.write(Data("Unknown subcommand '\(cmd)'\n".utf8))
            printUsage()
            exit(2)
        }
    }

    private static func printUsage() {
        print("""
        rune-hot — Fast hot reload & watch-mode UI verification for swift-rune

        USAGE:
          rune-hot build-runtime [--package-root DIR]
          rune-hot compile --sources FILE... --out PATH.dylib [--bin-path DIR] [--module NAME]
          rune-hot run --sources DIR_OR_FILE [--theme FILE.json] [--shaders DIR] [--snapshot-out OUT.png] [--bin-path DIR] [--headless]
          rune-hot test --sources DIR [--filter REGEX] [--diff BASELINE.png] [--snapshot-out ACTUAL.png] [--tolerance N] [--once]
          rune-hot diff --expected A.png --actual B.png [--out-diff DIFF.png] [--out-heatmap HEATMAP.png] [--tolerance N] [--max-diff-pct P]
          rune-hot web --dir DIST_DIR [--watch SRC_DIR] [--port 4173]
        """)
    }

    private static func value(for flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func values(for flag: String, in args: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == flag {
                i += 1
                while i < args.count && !args[i].hasPrefix("-") {
                    out.append(args[i])
                    i += 1
                }
            } else {
                i += 1
            }
        }
        return out
    }

    private static func resolveBinPath(explicit: String?, packageRoot: URL) -> URL {
        if let explicit {
            return URL(fileURLWithPath: explicit).standardizedFileURL
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["swift", "build", "--package-path", packageRoot.path, "--show-bin-path"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty {
            return URL(fileURLWithPath: raw).standardizedFileURL
        }
        return packageRoot.appendingPathComponent(".build/out/Products/Debug")
    }

    private static func runBuildRuntime(_ args: [String]) {
        let root = URL(fileURLWithPath: value(for: "--package-root", in: args) ?? FileManager.default.currentDirectoryPath)
        print("[rune-hot] Building dynamic umbrella product RuneDynamicRuntime...")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["swift", "build", "--package-path", root.path, "--product", "RuneDynamicRuntime"]
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            FileHandle.standardError.write(Data("[rune-hot] Failed to run swift build: \(error)\n".utf8))
            exit(1)
        }
        guard proc.terminationStatus == 0 else { exit(proc.terminationStatus) }
        let binPath = resolveBinPath(explicit: nil, packageRoot: root)
        if let dylib = HotDylibCompiler.locateDynamicRuntime(in: binPath) {
            print("[rune-hot] Ready: \(dylib.path)")
        } else {
            print("[rune-hot] Built in: \(binPath.path)")
        }
    }

    private static func runCompile(_ args: [String]) {
        let root = URL(fileURLWithPath: value(for: "--package-root", in: args) ?? FileManager.default.currentDirectoryPath)
        let sources = collectSwiftFiles(values(for: "--sources", in: args))
        guard !sources.isEmpty else {
            FileHandle.standardError.write(Data("[rune-hot] --sources requires at least one .swift file or directory\n".utf8))
            exit(2)
        }
        let binPath = resolveBinPath(explicit: value(for: "--bin-path", in: args), packageRoot: root)
        let moduleName = value(for: "--module", in: args) ?? "RuneHotPlugin"
        let outDir = value(for: "--out", in: args).map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        let compiler = HotDylibCompiler(config: HotDylibCompiler.Config(
            binPath: binPath,
            packageRoot: root,
            cacheDir: outDir,
            moduleName: moduleName
        ))
        switch compiler.compile(sourceFiles: sources) {
        case .success(let output):
            if let explicitOut = value(for: "--out", in: args) {
                let dest = URL(fileURLWithPath: explicitOut)
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.moveItem(at: output.dylibURL, to: dest)
                print(String(format: "[rune-hot] Compiled %@ in %.1f ms", dest.path, output.elapsedMs))
            } else {
                print(String(format: "[rune-hot] Compiled %@ in %.1f ms", output.dylibURL.path, output.elapsedMs))
            }
        case .failure(let failure):
            for e in failure.errors {
                FileHandle.standardError.write(Data("\(e.description)\n".utf8))
            }
            exit(1)
        }
    }

    private static func runWatchHost(_ args: [String]) {
        let root = URL(fileURLWithPath: value(for: "--package-root", in: args) ?? FileManager.default.currentDirectoryPath)
        let sourceArgs = values(for: "--sources", in: args)
        let watchRoots = sourceArgs.isEmpty ? [root.appendingPathComponent("Sources")] : sourceArgs.map { URL(fileURLWithPath: $0) }
        let binPath = resolveBinPath(explicit: value(for: "--bin-path", in: args), packageRoot: root)
        let moduleName = value(for: "--module", in: args) ?? "RuneHotPlugin"
        let themeURL = value(for: "--theme", in: args).map { URL(fileURLWithPath: $0) }
        let shaderDir = value(for: "--shaders", in: args).map { URL(fileURLWithPath: $0) }
        let snapshotOut = value(for: "--snapshot-out", in: args)

        if HotDylibCompiler.locateDynamicRuntime(in: binPath) == nil {
            runBuildRuntime(["--package-root", root.path])
        }

        let cacheDir = binPath.appendingPathComponent("rune-hot-cache", isDirectory: true)
        HotDylibLoader.cleanupStaleArtifacts(in: cacheDir)

        let compiler = HotDylibCompiler(config: HotDylibCompiler.Config(
            binPath: binPath,
            packageRoot: root,
            cacheDir: cacheDir,
            moduleName: moduleName
        ))

        let swiftFiles = collectSwiftFiles(sourceArgs)
        print("[rune-hot] Watching \(watchRoots.map(\.path).joined(separator: ", ")) (bin: \(binPath.path))")

        @Sendable func buildAndReport() {
            guard !swiftFiles.isEmpty else { return }
            switch compiler.compile(sourceFiles: swiftFiles) {
            case .success(let out):
                print(String(format: "[rune-hot] ✓ gen%llu -> %@ (%.1f ms)", out.generation, out.dylibURL.lastPathComponent, out.elapsedMs))
                if let snapshotOut {
                    let meta = """
                    {"dylib":"\(out.dylibURL.path)","generation":\(out.generation),"elapsedMs":\(out.elapsedMs)}
                    """
                    _ = HotSnapshotIO.atomicWrite(path: snapshotOut + ".hot.json", data: Data(meta.utf8))
                }
            case .failure(let failure):
                for e in failure.errors {
                    FileHandle.standardError.write(Data("[rune-hot] ✗ \(e.description)\n".utf8))
                }
            }
        }

        buildAndReport()

        var rootsToWatch = watchRoots
        if let themeURL { rootsToWatch.append(themeURL) }
        if let shaderDir { rootsToWatch.append(shaderDir) }

        do {
            let watcher = try HotFileWatcher(roots: rootsToWatch, debounceMs: 50) { events in
                let names = events.map { $0.url.lastPathComponent }.joined(separator: ", ")
                print("[rune-hot] Changed: \(names)")
                buildAndReport()
            }
            watcher.start()
            print("[rune-hot] Press Ctrl+C to stop watching.")
            dispatchMain()
        } catch {
            FileHandle.standardError.write(Data("[rune-hot] Watcher failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func runWatchTests(_ args: [String]) {
        let root = URL(fileURLWithPath: value(for: "--package-root", in: args) ?? FileManager.default.currentDirectoryPath)
        let sourceArgs = values(for: "--sources", in: args)
        let watchRoots = sourceArgs.isEmpty ? [root.appendingPathComponent("Sources"), root.appendingPathComponent("Tests")] : sourceArgs.map { URL(fileURLWithPath: $0) }
        let filter = value(for: "--filter", in: args)
        let baselinePath = value(for: "--diff", in: args)
        let snapshotPath = value(for: "--snapshot-out", in: args)
        let tolerance = Int(value(for: "--tolerance", in: args) ?? "2") ?? 2
        let maxDiffPct = Double(value(for: "--max-diff-pct", in: args) ?? "0.0") ?? 0.0
        let once = args.contains("--once")

        @Sendable func runTargetedTests() -> Int32 {
            let start = Date()
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            var swiftArgs = ["swift", "test", "--package-path", root.path]
            if let filter { swiftArgs.append(contentsOf: ["--filter", filter]) }
            proc.arguments = swiftArgs
            try? proc.run()
            proc.waitUntilExit()
            let ms = Date().timeIntervalSince(start) * 1000.0
            let icon = proc.terminationStatus == 0 ? "✓" : "✗"
            print(String(format: "[rune-hot test] %@ exit=%d (%.0f ms)", icon, proc.terminationStatus, ms))

            var status = proc.terminationStatus
            if let baselinePath, let snapshotPath,
               FileManager.default.fileExists(atPath: baselinePath),
               FileManager.default.fileExists(atPath: snapshotPath) {
                let diffCode = performVisualDiff(
                    expectedPath: baselinePath,
                    actualPath: snapshotPath,
                    outDiffPath: snapshotPath + ".diff.png",
                    outHeatmapPath: snapshotPath + ".heatmap.png",
                    outReportPath: snapshotPath + ".diff.json",
                    tolerance: tolerance,
                    maxDiffPct: maxDiffPct
                )
                if diffCode != 0 { status = diffCode }
            }
            return status
        }

        let initialStatus = runTargetedTests()
        if once { exit(initialStatus) }

        do {
            let watcher = try HotFileWatcher(roots: watchRoots, extensions: ["swift", "json", "metal", "glsl", "luau"], debounceMs: 120) { events in
                let names = events.map { $0.url.lastPathComponent }.joined(separator: ", ")
                print("[rune-hot test] File change (\(names)) -> re-running...")
                _ = runTargetedTests()
            }
            watcher.start()
            print("[rune-hot test] Watching for changes. Press Ctrl+C to exit.")
            dispatchMain()
        } catch {
            FileHandle.standardError.write(Data("[rune-hot test] Watcher failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func runVisualDiff(_ args: [String]) {
        guard let expectedPath = value(for: "--expected", in: args),
              let actualPath = value(for: "--actual", in: args) else {
            FileHandle.standardError.write(Data("[rune-hot diff] --expected and --actual are required\n".utf8))
            exit(2)
        }
        let outDiff = value(for: "--out-diff", in: args)
        let outHeatmap = value(for: "--out-heatmap", in: args)
        let outReport = value(for: "--out-report", in: args)
        let tolerance = Int(value(for: "--tolerance", in: args) ?? "2") ?? 2
        let maxDiffPct = Double(value(for: "--max-diff-pct", in: args) ?? "0.0") ?? 0.0
        let code = performVisualDiff(
            expectedPath: expectedPath,
            actualPath: actualPath,
            outDiffPath: outDiff,
            outHeatmapPath: outHeatmap,
            outReportPath: outReport,
            tolerance: tolerance,
            maxDiffPct: maxDiffPct
        )
        exit(code)
    }

    @Sendable
    private static func performVisualDiff(
        expectedPath: String,
        actualPath: String,
        outDiffPath: String?,
        outHeatmapPath: String?,
        outReportPath: String?,
        tolerance: Int,
        maxDiffPct: Double
    ) -> Int32 {
        do {
            let expected = try Frame.fromPNG(data: Data(contentsOf: URL(fileURLWithPath: expectedPath)))
            let actual = try Frame.fromPNG(data: Data(contentsOf: URL(fileURLWithPath: actualPath)))
            let result = VisualDiff.compare(
                expected: expected,
                actual: actual,
                tolerance: tolerance,
                maxDiffPct: maxDiffPct
            )
            let r = result.report
            let badge = r.passed ? "✓ PASS" : "✗ DIFF"
            print(String(
                format: "[rune-hot diff] %@ %.3f%% (%d/%d px) · maxCh=%d · PSNR=%.2f dB · maxΔE=%.4f (mean=%.4f)",
                badge, r.diffPct, r.differingPixels, r.totalPixels, r.maxChannelDelta, r.psnr, r.maxDeltaE, r.meanDeltaE
            ))
            if let outDiffPath, let png = try? result.magentaFrame.pngData() {
                _ = HotSnapshotIO.atomicWrite(path: outDiffPath, data: png)
            }
            if let outHeatmapPath, let png = try? result.heatmapFrame.pngData() {
                _ = HotSnapshotIO.atomicWrite(path: outHeatmapPath, data: png)
            }
            if let outReportPath {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let json = try? enc.encode(r) {
                    _ = HotSnapshotIO.atomicWrite(path: outReportPath, data: json)
                }
            }
            return r.passed ? 0 : 1
        } catch {
            FileHandle.standardError.write(Data("[rune-hot diff] Failed: \(error)\n".utf8))
            return 2
        }
    }

    /// Zero-dependency POSIX HTTP/1.1 + Server-Sent Events (`/__rune_hot`) dev server for Web/WASI live reload.
    private static func runWebDevServer(_ args: [String]) {
        #if os(WASI) || os(Windows)
        FileHandle.standardError.write(Data("[rune-hot web] POSIX socket dev server requires macOS or Linux\n".utf8))
        exit(1)
        #else
        let distDir = URL(fileURLWithPath: value(for: "--dir", in: args) ?? FileManager.default.currentDirectoryPath).standardizedFileURL
        let watchDir = value(for: "--watch", in: args).map { URL(fileURLWithPath: $0).standardizedFileURL } ?? distDir
        let port = UInt16(value(for: "--port", in: args) ?? "4173") ?? 4173

        final class SSEHub: @unchecked Sendable {
            let lock = NSLock()
            var clients: [Int32] = []
            var generation: UInt64 = 0

            func add(_ fd: Int32) {
                lock.lock(); clients.append(fd); lock.unlock()
            }

            func broadcastReload(files: [String]) {
                lock.lock()
                generation &+= 1
                let gen = generation
                let list = clients
                lock.unlock()
                let payload = "event: reload\ndata: {\"generation\":\(gen),\"files\":\(jsonArray(files))}\n\n"
                var dead: [Int32] = []
                payload.withCString { ptr in
                    let len = strlen(ptr)
                    for fd in list {
                        let written = send(fd, ptr, len, 0)
                        if written <= 0 { dead.append(fd) }
                    }
                }
                if !dead.isEmpty {
                    lock.lock()
                    clients.removeAll { dead.contains($0) }
                    lock.unlock()
                    for fd in dead { close(fd) }
                }
            }

            private func jsonArray(_ items: [String]) -> String {
                let escaped = items.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
                return "[" + escaped.joined(separator: ",") + "]"
            }
        }

        let hub = SSEHub()
        let watcher = try? HotFileWatcher(roots: [watchDir], debounceMs: 50) { events in
            let files = events.map { $0.url.lastPathComponent }
            print("[rune-hot web] Reloading browsers (\(files.joined(separator: ", ")))")
            hub.broadcastReload(files: files)
        }
        watcher?.start()

        #if canImport(Darwin)
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let sock = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard sock >= 0 else {
            FileHandle.standardError.write(Data("[rune-hot web] Failed to open socket\n".utf8))
            exit(1)
        }
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0, listen(sock, 32) == 0 else {
            FileHandle.standardError.write(Data("[rune-hot web] Failed to bind/listen on 127.0.0.1:\(port)\n".utf8))
            close(sock)
            exit(1)
        }

        print("[rune-hot web] Serving \(distDir.path) at http://127.0.0.1:\(port) (SSE: /__rune_hot)")
        while true {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(sock, $0, &len)
                }
            }
            guard client >= 0 else { continue }
            DispatchQueue.global(qos: .userInitiated).async {
                var buf = [UInt8](repeating: 0, count: 4096)
                let n = recv(client, &buf, buf.count, 0)
                guard n > 0 else { close(client); return }
                let req = String(decoding: buf[0..<n], as: UTF8.self)
                let firstLine = req.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
                let parts = firstLine.split(separator: " ")
                let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
                let cleanPath = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"

                if cleanPath == "/__rune_hot" {
                    let hdr = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\nAccess-Control-Allow-Origin: *\r\n\r\n: connected\n\n"
                    hdr.withCString { _ = send(client, $0, strlen($0), 0) }
                    hub.add(client)
                    return
                }

                let rel = (cleanPath == "/" ? "index.html" : String(cleanPath.dropFirst()))
                let fileURL = distDir.appendingPathComponent(rel).standardizedFileURL
                guard fileURL.path.hasPrefix(distDir.path), let data = try? Data(contentsOf: fileURL) else {
                    let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nNot Found"
                    notFound.withCString { _ = send(client, $0, strlen($0), 0) }
                    close(client)
                    return
                }
                let mime = Self.mimeType(for: fileURL.pathExtension.lowercased())
                let hdr = "HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nContent-Length: \(data.count)\r\nCache-Control: no-cache\r\nCross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp\r\nConnection: close\r\n\r\n"
                hdr.withCString { _ = send(client, $0, strlen($0), 0) }
                data.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        _ = send(client, base, raw.count, 0)
                    }
                }
                close(client)
            }
        }
        #endif
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "wasm": return "application/wasm"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "wgsl", "glsl", "vert", "frag": return "text/plain; charset=utf-8"
        case "png": return "image/png"
        case "svg": return "image/svg+xml"
        default: return "application/octet-stream"
        }
    }

    private static func collectSwiftFiles(_ paths: [String]) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for raw in paths {
            let url = URL(fileURLWithPath: raw).standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if url.pathExtension.lowercased() == "swift" { out.append(url) }
            } else if let en = fm.enumerator(at: url, includingPropertiesForKeys: nil) {
                while let item = en.nextObject() as? URL {
                    if item.pathExtension.lowercased() == "swift" { out.append(item) }
                }
            }
        }
        return out.sorted { $0.path < $1.path }
    }
}

RuneHotCLI.main()
#else
// rune-hot drives swiftc through Foundation.Process, which exists only on desktop platforms.
print("rune-hot is only available on macOS, Linux, and Windows.")
#endif
