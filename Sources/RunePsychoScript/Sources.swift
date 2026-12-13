// rune-psychoscript/src/sources.rs
import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

public let ENTRY = "init.js"
public let ENTRY_TS = "init.ts"
public let ENTRY_TSX = "init.tsx"
public let ENTRY_JSX = "init.jsx"

func normalizePath(_ path: String) -> String {
    var result = path.replacingOccurrences(of: "\\", with: "/")[...]
    while result.hasPrefix("./") { result = result.dropFirst(2) }
    return String(result.drop(while: { $0 == "/" }))
}
func isScriptPath(_ path: String) -> Bool {
    path.hasSuffix(".js") || path.hasSuffix(".jsx") || path.hasSuffix(".tsx") ||
        (path.hasSuffix(".ts") && !path.hasSuffix(".d.ts"))
}

/// A virtual script folder. Only files registered here are visible to require.
public struct Sources: Sendable, Equatable {
    private var files: [String: String] = [:]
    private var bytecode: [String: [UInt8]] = [:]
    var explicitEntry: String?
    var folderName: String?
    public init() {}
    public static func single(_ source: String) -> Self { Sources().with(ENTRY, source) }
    public func with(_ path: String, _ source: String) -> Self {
        var copy = self
        copy.insert(path, source)
        return copy
    }
    public mutating func insert(_ path: String, _ source: String) {
        let name = normalizePath(path)
        bytecode.removeValue(forKey: name)
        files[name] = source
    }
    public func withPSBC(_ path: String, _ bytes: [UInt8]) -> Self {
        var copy = self
        copy.insertPSBC(path, bytes)
        return copy
    }
    public mutating func insertPSBC(_ path: String, _ bytes: [UInt8]) {
        bytecode[normalizePath(path)] = bytes
    }
    public func entry(_ path: String) -> Self {
        var copy = self
        copy.explicitEntry = normalizePath(path)
        return copy
    }
    public func folder(_ name: String) -> Self {
        var copy = self
        copy.folderName = name
        return copy
    }
    public var entryPath: String {
        if let explicitEntry { return explicitEntry }
        return [ENTRY, ENTRY_TS, ENTRY_TSX, ENTRY_JSX].first {
            files[$0] != nil || bytecode[$0] != nil
        } ?? ENTRY
    }
    public func get(_ path: String) -> String? { files[path] }
    public func psbc(_ path: String) -> [UInt8]? { bytecode[path] }
    public var paths: [String] { Set(files.keys).union(bytecode.keys).sorted() }

    #if !os(WASI)
    public static func fromDir(_ path: String) throws -> Self { try fromDir(URL(fileURLWithPath: path)) }
    public static func fromDir(_ directory: URL) throws -> Self {
        let manager = FileManager.default
        var result = Self().folder(directory.lastPathComponent)
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        var active = Set<URL>()
        func walk(_ dest: URL, _ prefix: String) throws {
            guard active.insert(dest).inserted else { return }
            defer { active.remove(dest) }
            for item in try manager.contentsOfDirectory(at: dest, includingPropertiesForKeys: [.isDirectoryKey]) {
                let target = item.resolvingSymlinksInPath().standardizedFileURL
                // Ignore links leaving the selected script directory, and cycles.
                guard target.pathComponents.starts(with: root.pathComponents) else { continue }
                let name = prefix + item.lastPathComponent
                let info = try target.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if info.isDirectory == true {
                    try walk(target, name + "/")
                } else if info.isRegularFile == true, isScriptPath(name) || name.hasSuffix(".json") {
                    result.insert(name, try String(contentsOf: target, encoding: .utf8))
                }
            }
        }
        try walk(root, "")
        return result
    }
    #endif

    public func compile() throws -> Compiled { try bundle(nil, .automatic) }
    public func compileFrom(_ previous: Compiled) throws -> Compiled { try bundle(previous, .automatic) }
    public func compileParallel() throws -> Compiled { try bundle(nil, .parallel) }
    public func compileParallelFrom(_ previous: Compiled) throws -> Compiled { try bundle(previous, .parallel) }
    public func compileLazy() throws -> Compiled { try bundle(nil, .lazy) }
    public func compileLazyFrom(_ previous: Compiled) throws -> Compiled { try bundle(previous, .lazy) }

    private enum Mode { case automatic, parallel, lazy }
    private func bundle(_ previous: Compiled?, _ mode: Mode) throws -> Compiled {
        let entry = entryPath
        guard files[entry] != nil || bytecode[entry] != nil else { throw missingModule(entry) }
        var modules = [String: ModuleSlot]()
        var json = [String: String]()
        var pending = [ModuleSlot]()
        var sourceSize = 0, binarySize = 0
        for path in paths {
            let text = files[path], bytes = bytecode[path]
            if path.hasSuffix(".json") { json[path] = text; continue }
            guard isScriptPath(path) else { continue }
            if let old = previous?.modules[path], old.matches(text, bytes), mode == .lazy || old.isCached {
                if mode != .lazy { _ = try old.getOrCompile() }
                modules[path] = old
                continue
            }
            let slot = ModuleSlot(path, text, bytes)
            modules[path] = slot
            if mode != .lazy {
                pending.append(slot)
                if let bytes { binarySize += bytes.count }
                else { sourceSize += text?.utf8.count ?? 0 }
            }
        }
        if mode == .lazy {
            _ = try modules[entry]?.getOrCompile()
        } else {
            #if canImport(Dispatch) && !os(WASI)
            if pending.count >= 2 && (mode == .parallel || sourceSize >= 16 << 10 || binarySize >= 256 << 10) {
                // Cap simultaneous parsers on large workstations and compile
                // heavier modules first. Report failures in stable path order.
                let workers = min(pending.count, 4, ProcessInfo.processInfo.activeProcessorCount)
                let schedule = pending.sorted { $0.work > $1.work }
                DispatchQueue.concurrentPerform(iterations: workers) { worker in
                    for i in stride(from: worker, to: schedule.count, by: workers) {
                        _ = try? schedule[i].getOrCompile()
                    }
                }
            }
            #endif
            for slot in pending { _ = try slot.getOrCompile() }
        }
        return Compiled(modules: modules, json: json, folder: folderName, entry: entry)
    }
    var retainedBytes: Int {
        var bytes = (folderName?.utf8.count ?? 0) + (explicitEntry?.utf8.count ?? 0)
        for (k, v) in files { bytes += k.utf8.count + v.utf8.count }
        for (k, v) in bytecode { bytes += k.utf8.count + v.count }
        return bytes
    }
}
