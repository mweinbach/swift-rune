// rune-psychoscript/src/sources/compiled.rs
import Foundation

final class ModuleSlot: @unchecked Sendable {
    let path: String
    let source: String?
    let bytes: [UInt8]?
    private let lock = NSLock()
    private var cached: Result<CompiledModule, ScriptError>?
    private var attempted = false

    init(_ path: String, _ source: String?, _ bytes: [UInt8]?) {
        self.path = path
        self.source = source
        self.bytes = bytes
    }
    var work: Int { bytes?.count ?? ((source?.utf8.count ?? 0) * 32) }
    var isCached: Bool { lock.withLock { cached != nil } }
    var hasCachedModule: Bool { lock.withLock { if case .success = cached { return true }; return false } }
    var isCompiled: Bool { lock.withLock { attempted } }

    func matches(_ text: String?, _ bytes: [UInt8]?) -> Bool {
        guard self.bytes == bytes else { return false }
        if let text, let source { return source.utf8.elementsEqual(text.utf8) }
        return text == nil && source == nil
    }
    private func compile() throws -> CompiledModule {
        if let bytes {
            #if RunePsychoScriptRuntimeOnly
            return try PSBC.decode(bytes, at: path)
            #else
            do { return try PSBC.decode(bytes, at: path) }
            catch { if source?.isEmpty != false { throw error } }
            #endif
        }
        guard let source else { throw missingModule(path) }
        return try CompiledModule(name: path, body: wrappedModule(path, source))
    }
    func getOrCompile() throws -> CompiledModule {
        try lock.withLock {
            if let cached { return try cached.get() }
            let result: Result<CompiledModule, ScriptError>
            do { result = .success(try compile()) }
            catch { result = .failure(.from(error)) }
            cached = result
            attempted = true
            return try result.get()
        }
    }
    @discardableResult func releaseCompiled() -> Bool {
        lock.withLock {
            guard bytes != nil, case .success = cached else { return false }
            cached = nil
            return true
        }
    }
    var retainedBytes: Int {
        let code = lock.withLock {
            if case .success(let module) = cached { return module.retainedBytes }
            if case .failure(let error) = cached { return error.message.utf8.count }
            return 0
        }
        return path.utf8.count + (source?.utf8.count ?? 0) + (bytes?.count ?? 0) + code
    }
}

public struct Compiled: Sendable {
    let modules: [String: ModuleSlot]
    let json: [String: String]
    public let folder: String?
    public let entry: String

    public func withEntry(_ path: String) throws -> Self {
        let key = normalizePath(path)
        guard let slot = modules[key] else { throw missingModule(key) }
        _ = try slot.getOrCompile()
        return Self(modules: modules, json: json, folder: folder, entry: key)
    }
    public var compiledModuleCount: Int { modules.values.count(where: \.isCompiled) }
    public func hasSource(_ file: String) -> Bool { sourceText(file) != nil }
    public func sourceText(_ file: String) -> String? {
        let key = normalizePath(file)
        return modules[key]?.source ?? json[key]
    }
    func releaseCompiled() { for slot in modules.values { slot.releaseCompiled() } }
    var cachedModuleCount: Int { modules.values.count(where: \.hasCachedModule) }
    func retainedBytesDedup(_ seen: inout Set<ObjectIdentifier>) -> Int {
        var size = entry.utf8.count + (folder?.utf8.count ?? 0)
        for slot in modules.values where seen.insert(ObjectIdentifier(slot)).inserted { size += slot.retainedBytes }
        for (key, text) in json { size += key.utf8.count + text.utf8.count }
        return size
    }
}
