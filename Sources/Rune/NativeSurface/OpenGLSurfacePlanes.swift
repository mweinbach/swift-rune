#if canImport(CRuneGL) && !canImport(Metal)
import CRuneGL
#if os(Windows)
import CRuneWin32
#endif
import Foundation

/// Immutable GL_TEXTURE_2D bindings for one source revision. Names are valid
/// while this value and its importer live on the same current GL context.
/// Packed BGRA bytes use RGBA8 storage with a shader red/blue swap. P010
/// stores each little-endian word as two adjacent normalized byte channels.
public final class OpenGLSurfacePlanes: @unchecked Sendable {
    public let storageFormat: SurfacePixelFormat
    public let isDirect: Bool
    public let size: (UInt32, UInt32)
    private let frame: NativeSurfaceVideoFrame
    private let lock = NSLock()
    private var textures: [UInt32]
    private var leases: [ExternalSlotLease]
    fileprivate var byteLease: ByteFrameLease?

    fileprivate init(names: [UInt32], frame: NativeSurfaceVideoFrame,
                     direct: Bool, leases: [ExternalSlotLease]) {
        textures = names
        self.frame = frame
        self.leases = leases
        isDirect = direct
        size = frame.size
        storageFormat = direct && frame.format == .bgra ? .rgba : frame.format
    }

    public var names: [UInt32] { lock.withLock { textures } }
    public var texture: UInt32? { lock.withLock { textures.first } }
    public var chroma: UInt32? { lock.withLock { textures.count > 1 ? textures[1] : nil } }

    fileprivate func invalidate() {
        lock.withLock {
            textures.removeAll()
            leases.removeAll()
        }
    }

    deinit { leases.removeAll() }
}

/// Context-affine texture management. Views can be released by any thread.
/// Pruning deletes unreferenced textures only on the render thread. The fence
/// queue retains producer allocations until the last sampling pass completes.
internal final class OpenGLSurfaceContext {
    private struct Entry {
        weak var view: OpenGLSurfacePlanes?
    }
    private final class Tracker: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func begin() { lock.withLock { count += 1 } }
        func end() { lock.withLock { count -= 1 } }
        var isBusy: Bool { lock.withLock { count > 0 } }
    }

    private final class Submission: Sendable {
        let views: [OpenGLSurfacePlanes]
        let frames: [(NativeSurface, UInt64)]
        let at: ContinuousClock.Instant
        let tracker: Tracker
        let sample: OpenGLSurfaceTimer.Sample?

        init(views: [OpenGLSurfacePlanes], frames: [(NativeSurface, UInt64)], tracker: Tracker,
             sample: OpenGLSurfaceTimer.Sample?) {
            self.sample = sample
            self.views = views
            self.frames = frames
            self.at = ContinuousClock.now
            self.tracker = tracker
            tracker.begin()
            for (surface, id) in frames {
                surface.report(FrameTiming(frameId: id, submittedAt: at))
            }
        }

        func completed() {
            let now = ContinuousClock.now
            let times = sample?.interval()
            for (surface, id) in frames {
                var timing = FrameTiming(frameId: id, submittedAt: at)
                timing.completedAt = now
                timing.gpuStartSeconds = times?.start
                timing.gpuEndSeconds = times?.end
                surface.report(timing)
            }
        }

        deinit { tracker.end() }
    }
    private let handle: OpaquePointer
    private var contextLost = false
    let timer: OpenGLSurfaceTimer?
    let bytePool = ByteSurfacePool<UInt64>()
    private var entries: [UInt64: Entry] = [:]
    private let tracker = Tracker()
    private var worker: OpaquePointer?
    #if os(Linux) || os(Android)
    private let images = EGLImageCache(standalone: true)
    #endif
    #if os(Windows)
    private let sharedCopy = rune_win_shared_gl_available() != 0
    private var uploader: WindowsDecodedUploader?
    #endif
    #if os(Linux)
    private let supportsDmabuf: Bool
    #endif

    init(resolve: RuneGLPlaneResolve) throws {
        var error = [CChar](repeating: 0, count: 512)
        let context = error.withUnsafeMutableBufferPointer {
            rune_gl_planes_create(resolve, $0.baseAddress, $0.count)
        }
        guard let context else { throw Self.failure(error) }
        handle = context
        timer = OpenGLSurfaceTimer(resolve: resolve)
        #if os(Linux)
        supportsDmabuf = Dmabuf.noteDevice()
        #endif
    }

    private static func failure(_ error: [CChar]) -> NativeSurfaceError {
        .importFailed(String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    var hasSubmissions: Bool { tracker.isBusy }
    var uniformWrites: UInt64 { rune_gl_planes_uniform_writes(handle) }

    func configure(isGLES: Bool, vertex: String, fragment: String) throws {
        var error = [CChar](repeating: 0, count: 512)
        let ok = error.withUnsafeMutableBufferPointer {
            rune_gl_planes_configure(handle, isGLES ? 1 : 0, vertex, fragment, $0.baseAddress, $0.count)
        }
        guard ok != 0 else { throw Self.failure(error) }
    }

    func draw(_ source: RuneGLSurfaceDraw, viewport: SIMD4<Float>, blend: Int32) throws {
        var error = [CChar](repeating: 0, count: 512)
        var draw = source
        let ok = error.withUnsafeMutableBufferPointer {
            rune_gl_planes_draw(handle, viewport.x, viewport.y, viewport.z, viewport.w,
                                blend, &draw, $0.baseAddress, $0.count)
        }
        guard ok != 0 else { throw Self.failure(error) }
    }

    func submit(_ views: [OpenGLSurfacePlanes], frames: [(NativeSurface, UInt64)] = []) {
        guard !views.isEmpty else { return }
        let submission = Submission(views: views, frames: frames, tracker: tracker,
                                    sample: frames.isEmpty ? nil : timer?.end())
        let retained = Unmanaged.passRetained(submission)
        #if os(Linux) || os(Android)
        if worker == nil { worker = rune_gl_planes_completion_create(handle) }
        if rune_gl_completion_submit(worker, retained.toOpaque(), { pointer, completed in
            guard let pointer else { return }
            let batch = Unmanaged<Submission>.fromOpaque(pointer).takeRetainedValue()
            if completed != 0 { batch.completed() }
        }) != 0 { return }
        #elseif os(Windows)
        if worker == nil { worker = rune_win_gl_completion_create() }
        if let worker {
            if let fence = rune_gl_planes_submit(handle) {
                if rune_win_gl_completion_submit(worker, fence, retained.toOpaque(), { pointer, completed in
                    guard let pointer else { return }
                    let batch = Unmanaged<Submission>.fromOpaque(pointer).takeRetainedValue()
                    if completed != 0 { batch.completed() }
                }) != 0 { return }
                _ = rune_gl_planes_poll(handle, fence, 1)
            }
        }
        #endif
        retained.release()
        // A failed worker startup or submission still needs a GPU fence.
        // Drain older work first so observer delivery remains FIFO.
        stopWorker()
        if let fence = rune_gl_planes_submit(handle) { _ = rune_gl_planes_poll(handle, fence, 1) }
        submission.completed()
    }

    private func stopWorker(lost: Bool = false) {
        guard let previous = worker else { return }
        worker = nil
        #if os(Linux) || os(Android)
        rune_gl_completion_destroy(previous, lost ? 1 : 0)
        #elseif os(Windows)
        rune_win_gl_completion_destroy(previous, lost ? 1 : 0)
        #endif
    }

    func reap(wait: Bool) {
        if wait {
            stopWorker()
        } else {
            #if os(Linux) || os(Android)
            _ = rune_gl_completion_poll(worker)
            #elseif os(Windows)
            rune_win_gl_completion_poll_current()
            #endif
        }
        for (revision, entry) in entries where entry.view == nil && !bytePool.owns(revision) {
            rune_gl_planes_drop(handle, revision)
            entries.removeValue(forKey: revision)
        }
        #if os(Linux) || os(Android)
        images.begin()
        #endif
    }

    func clear() {
        bytePool.clear()
        reap(wait: true)
        #if os(Linux) || os(Android)
        images.clear()
        #endif
    }

    func abandon() {
        guard !contextLost else { return }
        contextLost = true
        bytePool.clear()
        stopWorker(lost: true)
        for entry in entries.values { entry.view?.invalidate() }
        #if os(Linux) || os(Android)
        images.clear()
        #endif
        timer?.close(contextLost: true)
        rune_gl_planes_abandon(handle)
    }

    deinit {
        if !contextLost {
            clear()
            for entry in entries.values { entry.view?.invalidate() }
            timer?.close()
            rune_gl_planes_destroy(handle)
        }
    }

    private func latch(_ frame: NativeSurfaceVideoFrame, revision: UInt64,
                       direct: Bool, leases: [ExternalSlotLease]) -> OpenGLSurfacePlanes? {
        let names = (0..<(frame.format.isBiplanar ? 2 : 1)).map {
            rune_gl_planes_texture(handle, revision, Int32($0))
        }
        guard !names.contains(0) else {
            rune_gl_planes_drop(handle, revision)
            return nil
        }
        let view = OpenGLSurfacePlanes(names: names, frame: frame, direct: direct, leases: leases)
        entries[revision] = Entry(view: view)
        return view
    }

    private func existing(_ revision: UInt64) -> OpenGLSurfacePlanes? {
        guard let entry = entries[revision] else { return nil }
        if let view = entry.view { return view }
        if bytePool.owns(revision) { return nil }
        rune_gl_planes_drop(handle, revision)
        entries.removeValue(forKey: revision)
        return nil
    }

    #if os(Linux) || os(Android)
    func direct(_ frame: NativeSurfaceVideoFrame, revision: UInt64, acquireFD: Int32) -> OpenGLSurfacePlanes? {
        if let view = existing(revision) { return view }
        let loaded: Bool
        switch frame.source {
        #if os(Linux)
        case .dmabuf(let buffer) where supportsDmabuf && frame.size == buffer.size && frame.format == buffer.format:
            loaded = buffer.importTextures(handle, cache: images, key: revision, token: revision, acquireFD: acquireFD)
        #endif
        #if os(Android)
        case .hardwareBuffer(let buffer) where frame.size == buffer.size && frame.format == buffer.format:
            loaded = buffer.importTextures(handle, cache: images, key: revision, token: revision, acquireFD: acquireFD)
        #endif
        default: return nil
        }
        guard loaded else { return nil }
        return latch(frame, revision: revision, direct: true, leases: images.takeLeases())
    }
    #endif

    #if os(Windows)
    func directWindows(_ frame: NativeSurfaceVideoFrame, revision: UInt64) throws -> OpenGLSurfacePlanes? {
        if let view = existing(revision) { return view }
        guard sharedCopy, case .shared(let shared) = frame.source, shared.texture.size == frame.size,
              shared.texture.format == frame.format else { return nil }
        if frame.format.isBiplanar && uploader == nil { uploader = try WindowsDecodedUploader() }
        guard try shared.copyOnGPU(renderer: handle, key: revision, token: revision, standalone: true,
                                   uploader: uploader) else { return nil }
        return latch(frame, revision: revision, direct: true, leases: [])
    }
    #endif

    func upload(_ frame: NativeSurfaceVideoFrame, revision: UInt64,
                surface: UInt, generation: UInt64, exported: Bool,
                planes: [Data]) throws -> OpenGLSurfacePlanes {
        if let view = existing(revision) { return view }
        guard let first = planes.first, let width = Int32(exactly: frame.size.0),
              let height = Int32(exactly: frame.size.1) else {
            throw NativeSurfaceError.dimensionsOutOfRange(width: frame.size.0, height: frame.size.1)
        }
        let second = planes.count == 2 ? planes[1] : Data()
        var error = [CChar](repeating: 0, count: 512)
        func write(_ previous: UInt64?, _ dirty: [SIMD4<UInt32>]?) throws -> UInt64 {
            let ok = first.withUnsafeBytes { a in
                second.withUnsafeBytes { b in
                    error.withUnsafeMutableBufferPointer { message in
                        let luma = a.bindMemory(to: UInt8.self).baseAddress
                        let chroma = b.bindMemory(to: UInt8.self).baseAddress
                        if case .bytes = frame.source {
                            return withGLSurfaceUpdate(previous: previous, dirty: dirty) { update in
                                rune_gl_planes_upload_regions(handle, revision, width, height,
                                    Int32(frame.format.rawValue), luma, a.count, chroma, b.count,
                                    update, message.baseAddress, message.count)
                            }
                        }
                        return rune_gl_planes_upload(handle, revision, width, height, Int32(frame.format.rawValue),
                                                    luma, a.count, chroma, b.count, message.baseAddress, message.count)
                    }
                }
            }
            guard ok != 0 else { throw Self.failure(error) }
            if let previous { entries.removeValue(forKey: previous) }
            return revision
        }
        var lease: ByteFrameLease?
        if case .bytes = frame.source {
            let slot = try bytePool.upload(surface: surface, frame: frame, revision: revision,
                                           generation: generation, exported: exported, writer: write)
            lease = slot.lease
        } else {
            _ = try write(nil, nil)
        }
        guard let view = latch(frame, revision: revision, direct: false, leases: []) else {
            bytePool.remove(surface: surface)
            throw NativeSurfaceError.importFailed("missing GL texture plane")
        }
        view.byteLease = lease
        return view
    }
}
#endif
