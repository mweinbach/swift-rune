#if canImport(CRuneGL)
import CRuneGL
import Foundation

/// Each GL context owns its linked programs. Translation uses a serial
/// worker on live surfaces. Driver calls, including deletion, stay on the
/// owner thread with its context current.
final class PortableGLElementShaders {
    static let recordWords = 7 + ElementShaderDraw.uniformBlockSize / MemoryLayout<UInt32>.stride
    private struct Entry {
        let hash: UInt64
        let program: UInt32
    }

    private var entries: [Entry] = []
    private var retired: [UInt32] = []
    private var records: [UInt32] = []
    private let memory = GpuCpuMemory()

    private func syncMemory() {
        let linked = entries.reduce(0) { $0 + ($1.program == 0 ? 0 : 1) }
        let backing = entries.capacity * MemoryLayout<Entry>.stride + retired.capacity * MemoryLayout<UInt32>.stride
        memory.sync(backing: backing, pipelines: linked + retired.count)
    }
    private var format: UInt64 { 1 } // The context chooses one isolated layer format at setup.
    var wake: Waker?
    var sync = false
    #if canImport(Dispatch) && !os(WASI)
    private let compiler = ElementShaderCompiler<String>(report: report) { spec, _, token in
        if token.isCancelled { throw CancellationError() }
        return try ElementShaderGLSL.source(for: spec)
    }
    #endif

    var count: Int { entries.count }
    var pending: Bool {
        #if canImport(Dispatch) && !os(WASI)
        compiler.checking
        #else
        false
        #endif
    }

    func takeRefresh() -> Bool {
        #if canImport(Dispatch) && !os(WASI)
        compiler.takeRefresh()
        #else
        false
        #endif
    }

    func setPrewarmShaders(_ shaders: some Sequence<ShaderSpec>) {
        #if canImport(Dispatch) && !os(WASI)
        compiler.setPrewarmShaders(shaders)
        #endif
    }

    var prewarmShaders: [ShaderSpec] {
        #if canImport(Dispatch) && !os(WASI)
        compiler.prewarmShaders
        #else
        []
        #endif
    }

    func prewarmShader(_ spec: ShaderSpec) {
        #if canImport(Dispatch) && !os(WASI)
        compiler.prewarmShader(spec, format: format)
        #endif
    }

    func warmElementShaders() {
        #if canImport(Dispatch) && !os(WASI)
        compiler.warmAfterPresentation(format: format)?(true)
        #endif
    }

    func waitElementShaders(on handle: OpaquePointer) {
        #if canImport(Dispatch) && !os(WASI)
        compiler.waitElementShaders()
        drain(on: handle)
        #endif
    }

    private func drain(on handle: OpaquePointer) {
        #if canImport(Dispatch) && !os(WASI)
        compiler.poll()
        // All completed demand and prewarm translations now share the
        // same bounded LRU. Link exactly those, without re-enqueuing a
        // canceled prewarm spec after the caller replaced the batch.
        for entry in compiler.entries where !entries.contains(where: { $0.hash == entry.hash }) {
            guard let source = entry.state.pipeline else { continue }
            admit(link(source, on: handle), hash: entry.hash)
        }
        releaseRetired(on: handle)
        #endif
    }

    func status(_ hash: UInt64) -> ShaderStatus {
        if let entry = entries.first(where: { $0.hash == hash }) {
            return entry.program == 0 ? .failed : .ready
        }
        return isBroken(hash) ? .failed : .pending
    }

    func sync(
        on handle: OpaquePointer, watched: [UInt64], wake: Waker?,
        report: (UInt64, ShaderStatus) -> Void
    ) {
        #if canImport(Dispatch) && !os(WASI)
        compiler.watch(watched, format: format, wake: wake)
        // The worker prepares source only. A successful GL link on the
        // owning context is the event that makes a program ready.
        drain(on: handle)
        for entry in compiler.entries {
            if case .broken = entry.state { report(entry.hash, .failed) }
        }
        #endif
        for entry in entries { report(entry.hash, entry.program == 0 ? .failed : .ready) }
        for hash in watched { report(hash, status(hash)) }
    }

    func isBroken(_ hash: UInt64) -> Bool {
        #if canImport(Dispatch) && !os(WASI)
        if compiler.isBroken(hash) { return true }
        #endif
        return entries.contains { $0.hash == hash && $0.program == 0 }
    }

    private static func report(_ reason: String) {
        let message = reason.split(separator: "\n").prefix(6).joined(separator: " | ")
        FileHandle.standardError.write(Data("rune: element shader failed to compile (\(message)), drawing unshaded\n".utf8))
    }

    private func program(for spec: ShaderSpec, on handle: OpaquePointer) -> UInt32? {
        let hash = spec.contentHash
        if let index = entries.firstIndex(where: { $0.hash == hash }) {
            let hit = entries.remove(at: index)
            entries.append(hit)
            return hit.program
        }
        let program: UInt32
        #if canImport(Dispatch) && !os(WASI)
        guard let source = compiler.pipeline(for: spec, format: format, wake: wake, sync: sync) else {
            return compiler.isBroken(hash) ? 0 : nil
        }
        program = link(source, on: handle)
        #else
        do {
            program = link(try ElementShaderGLSL.source(for: spec), on: handle)
        } catch {
            Self.report(String(describing: error))
            program = 0
        }
        #endif
        admit(program, hash: hash)
        return program
    }

    private func admit(_ program: UInt32, hash: UInt64) {
        if entries.count >= maxShaderPipelines {
            let evicted = entries.removeFirst()
            // A large frame can still reference a program evicted while
            // preparing its own later layers.
            if evicted.program != 0 { retired.append(evicted.program) }
        }
        entries.append(Entry(hash: hash, program: program))
        syncMemory()
    }

    private func link(_ source: String, on handle: OpaquePointer) -> UInt32 {
        var error = [CChar](repeating: 0, count: 2048)
        let program = source.withCString { rune_gl_element_program(handle, $0, &error, error.count) }
        if program == 0 {
            Self.report(String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        return program
    }

    private func releaseRetired(on handle: OpaquePointer) {
        guard !retired.isEmpty else { return }
        for program in retired { rune_gl_delete_element_program(handle, program) }
        retired.removeAll(keepingCapacity: true)
        syncMemory()
    }

    func withPrograms<T>(_ frame: RenderFrame, on handle: OpaquePointer, _ body: () throws -> T) rethrows -> T {
        guard !frame.elementShaders.isEmpty else { return try body() }
        records.removeAll(keepingCapacity: true)
        var current: [UInt64: UInt32] = [:]
        var checking = Set<UInt64>()
        var hidden = 0
        var cursor = 0
        for draw in frame.elementShaders.sorted(by: { $0.layerInstance < $1.layerInstance }) {
            guard let index = Int(exactly: draw.layerInstance), frame.instances.indices.contains(index),
                  frame.instances[index].params.y == KIND_LAYER,
                  frame.instances[index].params.w == layerShaderParam else { continue }
            while cursor <= index {
                let marker = frame.instances[cursor]
                if marker.params.y == KIND_LAYER && (hidden != 0 || marker.fill.w <= 0) {
                    hidden += 1
                } else if marker.params.y == KIND_LAYER_END && hidden > 0 {
                    hidden -= 1
                }
                cursor += 1
            }
            if hidden > 0 { continue }
            let hash = draw.spec.contentHash
            if current[hash] == nil && !checking.contains(hash) {
                if let name = program(for: draw.spec, on: handle) { current[hash] = name }
                else { checking.insert(hash) }
            }
            // Program zero marks an in-flight shader. Its parent must
            // not cache this temporary, unshaded fallback.
            if current[hash] == 0 { continue }
            records.append(draw.layerInstance)
            records.append(current[hash] ?? 0)
            records.append(UInt32(draw.pending.rawValue))
            for slot in draw.textures { records.append(slot.page ?? .max) }
            records.append(contentsOf: draw.uniformBlock(layerRect: .zero, srgbBlend: frame.srgbBlend))
        }
        defer { releaseRetired(on: handle) }
        return try records.withUnsafeBufferPointer { buffer in
            rune_gl_frame_element_textures(handle, buffer.baseAddress, buffer.count / Self.recordWords)
            defer { rune_gl_frame_element_textures(handle, nil, 0) }
            return try body()
        }
    }

    func close(on handle: OpaquePointer?) {
        #if canImport(Dispatch) && !os(WASI)
        compiler.shutdown()
        #endif
        if let handle {
            releaseRetired(on: handle)
            for entry in entries where entry.program != 0 { rune_gl_delete_element_program(handle, entry.program) }
        }
        entries = []
        retired = []
        records = []
        memory.sync()
        wake = nil
    }
}

extension PortableGLRenderer {
    func shaderStatus(_ spec: ShaderSpec) -> ShaderStatus { shaderStatusByHash(spec.contentHash) }

    func shaderStatusByHash(_ hash: UInt64) -> ShaderStatus {
        if gpuTracker.isLostOrTerminalFailed { return .pending }
        return elementShaderCache?.status(hash) ?? .pending
    }

    func syncElementShaderStatuses(watched: [UInt64], report: (UInt64, ShaderStatus) -> Void) {
        guard let handle, !gpuTracker.isLostOrTerminalFailed else { return }
        if let cache = elementShaderCache {
            cache.sync(on: handle, watched: watched, wake: elementShaderWake, report: report)
        } else if !watched.isEmpty {
            shaderCache().sync(on: handle, watched: watched, wake: elementShaderWake, report: report)
        }
    }

    func watchElementShaders(_ watched: [UInt64], report: (UInt64, ShaderStatus) -> Void) {
        syncElementShaderStatuses(watched: watched) { hash, status in
            if watched.contains(hash) { report(hash, status) }
        }
    }

    func setFrameWake(_ wake: Waker?) { elementShaderWake = wake }
    func setSyncElementShaders(_ sync: Bool) { syncElementShaders = sync }
    func withSyncElementShaders<T>(_ body: () throws -> T) rethrows -> T {
        let previous = syncElementShaders
        setSyncElementShaders(true)
        defer { setSyncElementShaders(previous) }
        return try body()
    }

    var elementShadersPending: Bool { elementShaderCache?.pending == true }
    var asyncPipelinesPending: Bool { elementShadersPending || subpixelCheck != nil || compactGlyphs.pending }
    func takeElementShaderRefresh() -> Bool {
        let check = subpixelCheck?.takeRefresh() == true
        let compact = compactGlyphs.takeRefresh()
        return elementShaderCache?.takeRefresh() == true || check || compact
    }
    @discardableResult func pollBreakerChecks() -> Bool { takeElementShaderRefresh() }

    private func shaderCache() -> PortableGLElementShaders {
        if let cache = elementShaderCache { return cache }
        let created = PortableGLElementShaders()
        elementShaderCache = created
        return created
    }

    func setPrewarmShaders(_ shaders: some Sequence<ShaderSpec>) { shaderCache().setPrewarmShaders(shaders) }
    var prewarmShaders: [ShaderSpec] { elementShaderCache?.prewarmShaders ?? [] }

    func prewarmShader(_ spec: ShaderSpec) {
        if handle != nil && !gpuTracker.isLostOrTerminalFailed { shaderCache().prewarmShader(spec) }
    }

    func warmElementShaders() {
        if handle != nil && !gpuTracker.isLostOrTerminalFailed { elementShaderCache?.warmElementShaders() }
    }

    func waitCompactGlyphs() {
        if let handle, !gpuTracker.isLostOrTerminalFailed { compactGlyphs.poll(handle: handle, wake: nil) }
    }

    func waitElementShaders() {
        if let handle, !gpuTracker.isLostOrTerminalFailed { elementShaderCache?.waitElementShaders(on: handle) }
    }

    func withElementShaders<T>(_ frame: RenderFrame, on handle: OpaquePointer,
                               _ body: () throws -> T) rethrows -> T {
        guard !frame.elementShaders.isEmpty else { return try body() }
        let cache = shaderCache()
        cache.wake = elementShaderWake
        cache.sync = syncElementShaders
        return try cache.withPrograms(frame, on: handle, body)
    }
}
#endif
