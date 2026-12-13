import Foundation
#if os(Windows)
import CRuneWin32
#endif
#if canImport(Metal)
import Metal
#elseif canImport(CRuneGL)
import CRuneGL
#endif

/// Logical plane residency for the direct import cache. Each revision is
/// counted once even when it is also waiting on a submission.
public struct ImportResidency: Sendable, Equatable {
    public private(set) var allocatedBytes: UInt64 = 0
    public private(set) var usedBytes: UInt64 = 0
    public private(set) var pinnedBytes: UInt64 = 0
    public private(set) var evictableBytes: UInt64 = 0
    public private(set) var inFlightBytes: UInt64 = 0
    public private(set) var allocations: UInt32 = 0

    public init() {}

    internal mutating func includeIdle(bytes: UInt64, planes: UInt32) {
        allocatedBytes += min(UInt64.max - allocatedBytes, bytes)
        evictableBytes += min(UInt64.max - evictableBytes, bytes)
        allocations += min(UInt32.max - allocations, planes)
    }

    internal mutating func include(_ image: ImportedSurface, inFlight: Bool, evictable: Bool) {
        include(format: image.format, size: image.size, inFlight: inFlight, evictable: evictable)
    }

    internal mutating func include(format: SurfacePixelFormat, size: (UInt32, UInt32),
                                   inFlight: Bool, evictable: Bool) {
        guard let sizes = try? format.planeByteSizes(width: size.0, height: size.1) else { return }
        let bytes = sizes.reduce(UInt64(0)) { $0 + min(UInt64.max - $0, UInt64($1)) }
        allocations += min(UInt32.max - allocations, UInt32(sizes.count))
        allocatedBytes += min(UInt64.max - allocatedBytes, bytes)
        usedBytes += min(UInt64.max - usedBytes, bytes)
        if inFlight {
            inFlightBytes += min(UInt64.max - inFlightBytes, bytes)
        } else if evictable {
            evictableBytes += min(UInt64.max - evictableBytes, bytes)
        } else {
            pinnedBytes += min(UInt64.max - pinnedBytes, bytes)
        }
    }
}

/// Direct imports can outlive several calls to import() before their owner
/// submits work. Limit the extra strong references to the last 64 distinct
/// revisions, matching MAX_PENDING_SUBMIT. A cache hit keeps its place.
internal struct PendingSurfaceImports {
    private static let limit = 64
    private var order: [UInt64] = []
    private var images: [UInt64: ImportedSurface] = [:]

    var isEmpty: Bool { images.isEmpty }
    var values: Dictionary<UInt64, ImportedSurface>.Values { images.values }
    subscript(_ revision: UInt64) -> ImportedSurface? { images[revision] }

    /// Return the retired import so the caller can fence its plane storage
    /// and release any producer callbacks after the mutation is complete.
    mutating func record(_ image: ImportedSurface) -> ImportedSurface? {
        guard images[image.revision] == nil else { return nil }
        let retired = order.count == Self.limit ? images.removeValue(forKey: order.removeFirst()) : nil
        order.append(image.revision)
        images[image.revision] = image
        return retired
    }

    mutating func remove(_ revision: UInt64) -> ImportedSurface? {
        guard let index = order.firstIndex(of: revision) else { return nil }
        order.remove(at: index)
        return images.removeValue(forKey: revision)
    }

    mutating func takeAll() -> [UInt64: ImportedSurface] {
        let submitted = images
        images = [:]
        order.removeAll(keepingCapacity: true)
        return submitted
    }
}

/// Direct two-plane and packed surface imports for custom render passes.
/// Use one importer per renderer, from its render thread. Calling
/// noteFrameSubmitted() ages entries but retains the preceding frame so an
/// unchanged video surface can be reused across presentations.
public final class SurfaceImporter {
    #if canImport(Metal)
    internal let renderer: SurfaceRenderer
    #if canImport(CoreVideo) && canImport(IOSurface)
    public var livePlanes: Int { renderer.livePlanes }
    #endif

    public init(device: MTLDevice) throws {
        renderer = try SurfaceRenderer(device: device)
    }

    /// With a command buffer the frame is retained through completion
    /// immediately. Otherwise encode waits before sampling, then submit the
    /// command buffer through this importer.
    public func `import`(_ surface: NativeSurface,
                         commandBuffer: MTLCommandBuffer? = nil) throws -> ImportedSurface? {
        try renderer.surfaceTexture(for: surface, commandBuffer: commandBuffer)
    }

    public func encodeWaits(on commandBuffer: MTLCommandBuffer) {
        renderer.encodeWaits(on: commandBuffer)
    }

    public func submit(_ commandBuffer: MTLCommandBuffer) { renderer.submit(commandBuffer) }

    public var hasPendingSubmit: Bool { renderer.hasPendingSubmit }
    public func noteFrameSubmitted() { renderer.noteFrameSubmitted() }
    public func clear() { renderer.clear() }
    public func pruneStale() { renderer.pruneStale() }
    public func trimUnused() { renderer.trimUnused() }
    public func residency() -> ImportResidency { renderer.residency() }
    #else
    private struct Entry {
        // The cache key is the address of the source's shared state.
        let surface: NativeSurface
        var image: ImportedSurface
        var generation: UInt64
        var lastDirectGeneration: UInt64?
    }
    private var cache: [UInt: Entry] = [:]
    private var generation: UInt64 = 0
    #if os(Windows)
    private var importedSharedTextures = false
    #endif
    private var pending = PendingSurfaceImports()

    #if canImport(CRuneGL)
    internal private(set) var gl: OpenGLSurfaceContext?

    /// Open immutable desktop GL 3.3 or GLES 3 textures for custom render
    /// passes. Keep the same GL context current during imports, submission
    /// and destruction. Use polls to retire producer fences while idle.
    public init(glResolver: RuneGLPlaneResolve) throws {
        gl = try OpenGLSurfaceContext(resolve: glResolver)
    }

    public var hasPendingCompletions: Bool { gl?.hasSubmissions == true }

    /// A lost context cannot issue the fences or deletion commands used on
    /// clean shutdown. Invalidate exported names before dropping the cache.
    internal func abandon() {
        gl?.abandon()
        gl = nil
        cache.removeAll()
        pending = PendingSurfaceImports()
    }

    @discardableResult
    public func pollCompletions() -> Bool {
        gl?.reap(wait: false)
        return hasPendingCompletions
    }

    /// Flush the custom GL sampling pass and protect its plane storage
    /// through completion. This also advances the direct cache generation.
    public func submit() { noteFrameSubmitted() }

    internal func retainGLPlacements(_ keys: Set<UInt>) {
        let old = cache
        cache = cache.filter { key, entry in
            keys.contains(key) || entry.lastDirectGeneration.map { generation &- $0 <= 1 } == true
        }
        withExtendedLifetime(old) {}
        gl?.bytePool.retain(Set(cache.keys))
        gl?.reap(wait: false)
    }

    internal func submitGL(_ frames: [(NativeSurface, ImportedSurface)]) {
        var direct = pending.takeAll()
        generation &+= 1
        for (_, image) in frames { direct[image.revision] = image }
        gl?.submit(direct.values.compactMap(\.glTextures), frames: frames.map { ($0.0, $0.1.frameId) })
    }

    private func recordDirect(_ image: ImportedSurface) {
        guard image.glTextures != nil else { return }
        if let retired = pending.record(image)?.glTextures {
            // GL work may already have sampled this texture. Preserve its
            // producer lease until all preceding draws have completed.
            gl?.submit([retired])
        }
    }

    deinit {
        if let gl {
            gl.submit(pending.values.compactMap(\.glTextures))
            gl.clear()
        }
    }
    #endif

    public init() {}

    /// Immutable tightly packed software textures can be used independently
    /// of a graphics context, including on platforms with CPU-only readback.
    public func `import`(_ surface: NativeSurface) throws -> ImportedSurface? {
        try importSurface(surface, placement: false)
    }

    internal func importSurface(_ surface: NativeSurface, placement: Bool) throws -> ImportedSurface? {
        pruneStale()
        let key = surface.key
        #if canImport(CRuneGL) && (os(Linux) || os(Android))
        var acquired: OpenGLSurfacePlanes?
        let snapshot = surface.acquireSnapshot { frame, revision, fence in
            guard let gl, let fd = fence.syncFileDescriptor else { return false }
            acquired = gl.direct(frame, revision: revision, acquireFD: fd)
            return acquired != nil
        }
        #elseif canImport(CRuneGL) && os(Windows)
        var acquired: OpenGLSurfacePlanes?
        let snapshot = surface.acquireSnapshot { frame, revision, fence in
            guard let gl, fence.d3d12 != nil else { return false }
            do {
                acquired = try gl.directWindows(frame, revision: revision)
                return acquired != nil
            } catch {
                surface.setLastError(String(describing: error))
                return false
            }
        }
        #else
        let snapshot = surface.renderSnapshot()
        #endif
        guard let shot = snapshot else {
            cache.removeValue(forKey: key)
            #if canImport(CRuneGL)
            gl?.bytePool.remove(surface: key)
            #endif
            return nil
        }
        if var hit = cache[key], hit.image.revision == shot.revision {
            hit.generation = generation
            if !placement { hit.lastDirectGeneration = generation }
            hit.image.mirrored = shot.mirrored
            cache[key] = hit
            #if canImport(CRuneGL)
            if !placement {
                gl?.bytePool.markExported(surface: key, revision: shot.revision)
                recordDirect(hit.image)
            }
            #endif
            return hit.image
        }

        let frame = shot.frame
        #if os(Windows)
        if case .shared = frame.source { importedSharedTextures = true }
        #endif
        var image = ImportedSurface(frameId: frame.id, revision: shot.revision, size: frame.size,
                                    format: frame.format, color: frame.color,
                                    orient: frame.orient, mirrored: shot.mirrored)
        do {
            #if canImport(CRuneGL)
            #if os(Linux) || os(Android)
            image.glTextures = acquired ?? gl?.direct(frame, revision: shot.revision, acquireFD: -1)
            #elseif os(Windows)
            image.glTextures = try acquired ?? gl?.directWindows(frame, revision: shot.revision)
            #endif
            if case .bytes = frame.source {
                if !placement { gl?.bytePool.markExported(surface: key, revision: shot.revision) }
            } else {
                gl?.bytePool.remove(surface: key)
            }
            if image.glTextures == nil {
                image.planes = try frame.bytePlanes()
                image.glTextures = try gl?.upload(frame, revision: shot.revision, surface: key,
                                                  generation: generation, exported: !placement, planes: image.planes)
            }
            #else
            image.planes = try frame.bytePlanes()
            #endif
            image.handle = frame.handle
            image.capturedFrame = frame
            image.hdrPeakNits = frame.hdrPeakNits
            cache[key] = Entry(surface: surface, image: image, generation: generation,
                               lastDirectGeneration: placement ? nil : generation)
            #if canImport(CRuneGL)
            if !placement { recordDirect(image) }
            #endif
            surface.setLastError(nil)
            return image
        } catch {
            cache.removeValue(forKey: key)
            surface.setLastError(String(describing: error))
            throw error
        }
    }
    public var hasPendingSubmit: Bool { !pending.isEmpty }

    public func noteFrameSubmitted() {
        #if canImport(CRuneGL)
        submitGL([])
        #else
        generation &+= 1
        let old = pending.takeAll()
        withExtendedLifetime(old) {}
        #endif
    }

    public func clear() {
        #if canImport(CRuneGL)
        if let gl { gl.submit(pending.values.compactMap(\.glTextures)) }
        #endif
        let old = (cache, pending)
        cache.removeAll()
        pending = PendingSurfaceImports()
        withExtendedLifetime(old) {}
        #if canImport(CRuneGL)
        gl?.clear()
        #endif
        #if os(Windows)
        if importedSharedTextures { rune_win_shared_trim() }
        importedSharedTextures = false
        #endif
    }

    public func pruneStale() {
        let old = cache
        cache = cache.filter { generation &- $0.value.generation <= 1 }
        withExtendedLifetime(old) {}
        #if canImport(CRuneGL)
        gl?.bytePool.retain(Set(cache.keys))
        gl?.reap(wait: false)
        #endif
    }

    public func trimUnused() {
        pruneStale()
        #if canImport(CRuneGL)
        gl?.bytePool.trimUnused(generation: generation, shown: Set(cache.keys))
        gl?.reap(wait: false)
        #endif
        #if os(Windows)
        for entry in cache.values where entry.generation != generation {
            entry.surface.windowsSources.trimIdle()
        }
        #endif
    }

    public func residency() -> ImportResidency {
        var result = ImportResidency()
        for image in pending.values {
            result.include(image, inFlight: true, evictable: false)
        }
        for entry in cache.values where pending[entry.image.revision] == nil {
            result.include(entry.image, inFlight: false, evictable: entry.generation != generation)
        }
        #if canImport(CRuneGL)
        gl?.bytePool.includeIdle(in: &result)
        #endif
        #if os(Windows)
        if importedSharedTextures {
            var planes: UInt32 = 0
            let bytes = rune_win_shared_idle_bytes(&planes)
            result.includeIdle(bytes: bytes, planes: planes)
        }
        #endif
        return result
    }
    #endif

    public func importExternal(_ surface: NativeSurface,
                               options: ExternalTextureOptions = .init()) throws -> ExternalSurface? {
        try self.import(surface)?.externalTexture(options: options)
    }
}

public extension NativeSurface {
    func externalTexture(using importer: SurfaceImporter,
                         options: ExternalTextureOptions = .init()) throws -> ExternalSurface? {
        try importer.importExternal(self, options: options)
    }
}
