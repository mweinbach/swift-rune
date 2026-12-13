import RuneRef

/// Opaque driver binaries in Rune's device- and application-specific archive.
/// Include the full program source, specialization and compiler options in
/// `program`. The calling compositor owns pipeline creation and validation.
public struct CompositorPipelineCache: Sendable {
    public struct Binary: Sendable, Equatable {
        public let format: UInt32
        public let bytes: [UInt8]
        public init(format: UInt32, bytes: [UInt8]) {
            self.format = format
            self.bytes = bytes
        }
    }

    private let lookup: @Sendable ([UInt8]) -> Binary?
    private let update: @Sendable ([UInt8], Binary?) -> Void
    private let flush: @Sendable () -> Void

    #if canImport(CRuneGL) && (os(Linux) || os(Android) || os(Windows))
    private let deviceCache: GLDeviceProgramCache

    init(_ cache: GLDeviceProgramCache) {
        deviceCache = cache
        lookup = { key in
            let binary = cache.begin(key)
            defer { cache.finish(key, binary: nil, invalid: false) }
            return binary.map { Binary(format: $0.format, bytes: $0.bytes) }
        }
        update = { key, binary in
            _ = cache.begin(key)
            let value = binary.map { GLProgramArchive.Binary(format: $0.format, bytes: $0.bytes) }
            cache.finish(key, binary: value, invalid: value == nil)
        }
        flush = { cache.notePipelineCompiled() }
    }
    #endif

    /// Route a synchronous shader link through the frame's device archive.
    /// The GL loader validates the current driver before using the cache.
    package func withProgramCache<T>(_ link: () throws -> T) rethrows -> T {
        #if canImport(CRuneGL) && (os(Linux) || os(Android) || os(Windows))
        return try GLProgramCache.$requested.withValue(deviceCache, operation: link)
        #else
        return try link()
        #endif
    }

    private static func key(_ program: [UInt8]) -> [UInt8] {
        // Keep user keys disjoint from the renderer's own program keys.
        Blake3.hash(chunks: [Array("rune-compositor-v1\0".utf8), program])
    }

    public func binary(for program: [UInt8]) -> Binary? { lookup(Self.key(program)) }

    /// Replace a successful build, or discard an entry rejected by the driver.
    public func store(_ binary: Binary?, for program: [UInt8]) {
        update(Self.key(program), binary)
    }

    /// Schedule a save after a build batch if the archive still has unsaved changes.
    public func notePipelineCompiled() { flush() }
}

extension CompositorFrame {
    /// Available only when the current backend, driver and startup cache policy
    /// permit Rune's persistent pipeline archive.
    public func pipelineCache() -> CompositorPipelineCache? {
        #if canImport(CRuneGL) && (os(Linux) || os(Android) || os(Windows))
        guard isActiveFrame, let renderer = openGLRenderer else { return nil }
        return GLProgramCache.shared.compositorCache(for: renderer.adapter)
        #else
        return nil
        #endif
    }

    public func notePipelineCompiled() { pipelineCache()?.notePipelineCompiled() }
}
