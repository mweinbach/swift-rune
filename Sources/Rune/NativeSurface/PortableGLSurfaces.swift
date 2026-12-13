#if canImport(CRuneGL)
import CRuneGL
import Foundation
#if os(Windows)
import CRuneWin32
#endif

internal func withGLSurfaceUpdate<Result>(previous: UInt64?, dirty: [SIMD4<UInt32>]?,
    _ body: (RuneGLSurfaceUpdate) throws -> Result) rethrows -> Result {
    try (dirty ?? []).withUnsafeBytes { bytes in
        try body(RuneGLSurfaceUpdate(previous: previous ?? 0, rects: bytes.bindMemory(to: UInt32.self).baseAddress,
                                     count: dirty?.count ?? 0, partial: dirty == nil ? 0 : 1))
    }
}

/// Keeps the latest uploaded source planes alive separately from Rune's glyph and image atlases.
/// Multiple placements of one stream share a texture and one immutable snapshot per presentation.
internal final class PortableGLSurfaces {
    let surfaceDamage = NativeSurfaceDamageTracker()
    private typealias Snapshot = (frame: NativeSurfaceVideoFrame, mirrored: Bool, revision: UInt64)
    private struct Resident {
        let surface: NativeSurface // keep identity valid even when the view is rebuilt
        let revision: UInt64
        let token: UInt64
        var direct = false
        var byteLease: ByteFrameLease?
    }
    private let handle: OpaquePointer
    private let timer: OpenGLSurfaceTimer?
    #if os(Linux)
    private var supportsDmabuf = false
    #endif
    #if os(Linux) || os(Android)
    private let images = EGLImageCache()
    private var externalFrames: [NativeSurfaceVideoFrame] = []
    #endif
    #if os(Windows)
    private let directSharedCopy = rune_win_shared_gl_available() != 0
    private var planeUploaders: [UInt: WindowsDecodedUploader] = [:]

    private func uploader(for key: UInt) throws -> WindowsDecodedUploader {
        if let result = planeUploaders[key] { return result }
        let result = try WindowsDecodedUploader()
        planeUploaders[key] = result
        return result
    }
    private var attemptedWorker = false
    #endif
    #if os(Windows) || os(Linux) || os(Android)
    private var completionWorker: OpaquePointer?
    private final class Completion: @unchecked Sendable {
        let at: ContinuousClock.Instant
        let frames: [(surface: NativeSurface, frameID: UInt64)]
        let sample: OpenGLSurfaceTimer.Sample?
        private var leases: [ExternalSlotLease]
        let held: [NativeSurfaceVideoFrame]
        deinit {
            // Return cache slots before a released producer can publish again.
            leases.removeAll()
        }
        init(at: ContinuousClock.Instant, frames: [(surface: NativeSurface, frameID: UInt64)],
             sample: OpenGLSurfaceTimer.Sample?, held: [NativeSurfaceVideoFrame] = [],
             leases: [ExternalSlotLease] = []) {
            self.sample = sample
            self.leases = leases
            self.held = held
            self.at = at
            self.frames = frames
        }

        func finish() {
            let completed = ContinuousClock.now
            let times = sample?.interval()
            for (surface, id) in frames {
                surface.report(FrameTiming(frameId: id, submittedAt: at, completedAt: completed,
                                           gpuStartSeconds: times?.start, gpuEndSeconds: times?.end))
            }
        }
    }
    #endif
    private var residents: [UInt: Resident] = [:]
    let bytePool = ByteSurfacePool<UInt64>()
    private var frameGeneration: UInt64 = 0
    private var nextToken: UInt64 = 0
    private var participants: [(surface: NativeSurface, frameID: UInt64)] = []
    #if !(os(Linux) || os(Android))
    private struct Submission {
        let fence: UnsafeMutableRawPointer
        let at: ContinuousClock.Instant
        let frames: [(surface: NativeSurface, frameID: UInt64)]
        let sample: OpenGLSurfaceTimer.Sample?
    }
    private var pending: [Submission] = []
    #endif

    init(handle: OpaquePointer, resolver: RuneGLResolve, shaderSource: (String) throws -> String) throws {
        self.handle = handle
        let vert = try shaderSource("surface.vert")
        let frag = try shaderSource("surface.frag")
        try Self.check { rune_gl_configure_surfaces(handle, vert, frag, $0, $1) }
        #if os(Linux)
        supportsDmabuf = Dmabuf.noteDevice()
        #endif
        #if os(Android)
        HardwareBuffer.noteDevice(handle)
        #endif
        #if os(Linux) || os(Android)
        completionWorker = rune_gl_completion_create(handle)
        guard completionWorker != nil else { throw NativeSurfaceError.importFailed("Cannot create the GL completion receiver") }
        #endif
        timer = OpenGLSurfaceTimer(resolve: resolver)
    }

    private static func check(_ operation: (UnsafeMutablePointer<CChar>, Int) -> Int32) throws {
        var message = [CChar](repeating: 0, count: 1024)
        let result = message.withUnsafeMutableBufferPointer { operation($0.baseAddress!, $0.count) }
        if result == 0 {
            let description = String(decoding: message.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            throw NativeSurfaceError.importFailed(description)
        }
    }

    func prepare(_ draws: [SurfaceDraw], srgbBlend: Bool, punched: Set<UInt> = [],
                 viewport: (UInt32, UInt32) = (.max, .max)) throws -> [RuneGLSurfaceDraw] {
        #if os(Linux) || os(Android)
        if needsCompletionPoll { _ = pollCompletions() }
        images.begin()
        externalFrames.removeAll(keepingCapacity: true)
        #else
        reap(wait: false)
        #endif
        frameGeneration &+= 1
        participants.removeAll(keepingCapacity: true)
        var prepared: [RuneGLSurfaceDraw] = []
        var tracked: [TrackedSurfaceDraw] = []
        tracked.reserveCapacity(draws.count)
        var kept: [UInt: Resident] = [:]
        var snapshots: [UInt: Snapshot] = [:]
        prepared.reserveCapacity(draws.count)
        for draw in draws where draw.rect.z > 0 && draw.rect.w > 0 {
            let surface = draw.surface
            let key = surface.key
            if punched.contains(key), let shot = surface.renderSnapshot() {
                // DirectComposition owns this picture. The UI only needs its
                // normal geometry and rounded/faded coverage in painter order.
                prepared.append(Self.prepare(draw, frame: shot.frame, mirrored: shot.mirrored,
                                             srgbBlend: srgbBlend, token: 0, punch: true))
                tracked.append(TrackedSurfaceDraw(draw, frame: shot.frame, revision: shot.revision,
                                                  mirrored: shot.mirrored, punch: true, viewport: viewport))
                continue
            }
            let cached = kept[key] ?? residents[key]
            #if os(Linux) || os(Android)
            // Native acquire waits are only queued if the driver accepted
            // the image. Failed imports can still be deferred and copied.
            var acquired: Resident?
            let current = snapshots[key] ?? surface.acquireSnapshot { frame, revision, fence in
                if let cached, cached.direct, cached.revision == revision { return true }
                guard let fd = fence.syncFileDescriptor else { return false }
                nextToken &+= 1
                guard importExternal(frame, key: key, token: nextToken, acquireFD: fd) else { return false }
                acquired = Resident(surface: surface, revision: revision, token: nextToken, direct: true)
                return true
            }
            guard let shot = current else { continue }
            let existing = acquired ?? cached
            #elseif os(Windows)
            let current = snapshots[key] ?? surface.acquireSnapshot { frame, revision, fence in
                guard directSharedCopy, fence.d3d12 != nil,
                      case .shared(let shared) = frame.source else { return false }
                if cached?.revision == revision { return true }
                do {
                    try shared.withSnapshot(gpuCopy: true) { _ in }
                    return true
                } catch {
                    surface.setLastError(String(describing: error))
                    return false
                }
            }
            guard let shot = current else { continue }
            let existing = cached
            #else
            guard let shot = snapshots[key] ?? surface.renderSnapshot() else { continue }
            let existing = cached
            #endif
            snapshots[key] = shot
            let resident: Resident
            if let existing, existing.revision == shot.revision {
                resident = existing
            } else {
                nextToken &+= 1
                var image = Resident(surface: surface, revision: shot.revision, token: nextToken)
                do {
                    #if os(Linux) || os(Android)
                    image.direct = importExternal(shot.frame, key: key, token: nextToken, acquireFD: -1)
                    #endif
                    if case .bytes = shot.frame.source {
                        let token = nextToken
                        let content = try bytePool.upload(surface: key, frame: shot.frame,
                                                          revision: shot.revision, generation: frameGeneration) { old, dirty in
                            try upload(shot.frame, key: key, token: token, previous: old, dirty: dirty)
                            return token
                        }
                        image.byteLease = content.lease
                        if content.storage != token {
                            image = Resident(surface: surface, revision: shot.revision, token: content.storage,
                                             byteLease: content.lease)
                        }
                    } else if !image.direct {
                        try upload(shot.frame, key: key, token: nextToken)
                    }
                    surface.setLastError(nil)
                } catch {
                    surface.setLastError(String(describing: error))
                    if case .dmabuf(let buffer) = shot.frame.source {
                        buffer.failRead(.importFailed(String(describing: error)))
                        continue
                    }
                    #if os(Android)
                    if case .hardwareBuffer = shot.frame.source { continue }
                    #endif
                    #if os(Windows)
                    if case .shared = shot.frame.source { continue }
                    #if canImport(CRuneMedia)
                    if case .decoded = shot.frame.source { continue }
                    #endif
                    #endif
                    // The driver prunes only after a successful draw. Roll
                    // back uploads from this attempt so an aborted frame
                    // cannot leave slots without a resident surface owner.
                    for (key, staged) in kept where staged.byteLease != nil && staged.token != residents[key]?.token {
                        bytePool.discardPrepared(surface: key, revision: staged.revision)
                        rune_gl_surface_trim_slot(handle, UInt64(key), staged.token)
                    }
                    participants.removeAll(keepingCapacity: true)
                    throw error
                }
                resident = image
            }
            #if os(Linux) || os(Android)
            if resident.direct, kept[key] == nil { externalFrames.append(shot.frame) }
            #endif
            kept[key] = resident
            prepared.append(Self.prepare(draw, frame: shot.frame, mirrored: shot.mirrored,
                                         srgbBlend: srgbBlend, token: resident.token))
            tracked.append(TrackedSurfaceDraw(draw, frame: shot.frame, revision: shot.revision,
                                              mirrored: shot.mirrored, punch: false, viewport: viewport))
            participants.append((surface, shot.frame.id))
        }
        #if os(Windows)
        for key in planeUploaders.keys {
            if let frame = snapshots[key]?.frame {
                #if canImport(CRuneMedia)
                if case .decoded = frame.source { continue }
                #endif
                if frame.format.isBiplanar, case .shared = frame.source { continue }
            }
            planeUploaders.removeValue(forKey: key)
        }
        #endif
        bytePool.retain(Set(kept.compactMap { $0.value.byteLease == nil ? nil : $0.key }))
        residents = kept
        surfaceDamage.update(tracked, srgb: srgbBlend, headroom: 1, viewport: viewport)
        timer?.begin(observed: participants.contains { $0.surface.isObserved })
        return prepared
    }

    #if os(Linux) || os(Android)
    private func importExternal(_ frame: NativeSurfaceVideoFrame, key: UInt, token: UInt64, acquireFD: Int32) -> Bool {
        #if os(Linux)
        if supportsDmabuf, case .dmabuf(let buffer) = frame.source, frame.size == buffer.size, frame.format == buffer.format {
            return buffer.importTextures(handle, cache: images, key: UInt64(key), token: token, acquireFD: acquireFD)
        }
        #endif
        #if os(Android)
        if case .hardwareBuffer(let buffer) = frame.source, frame.size == buffer.size, frame.format == buffer.format {
            return buffer.importTextures(handle, cache: images, key: UInt64(key), token: token, acquireFD: acquireFD)
        }
        #endif
        return false
    }
    #endif

    private func upload(_ frame: NativeSurfaceVideoFrame, key: UInt, token: UInt64, previous: UInt64? = nil,
                        dirty: [SIMD4<UInt32>]? = nil) throws {
        #if os(Windows)
        #if canImport(CRuneMedia)
        if case .decoded(let picture) = frame.source {
            if !directSharedCopy {
                if try picture.withSoftwarePlanes({ y, uv in
                    try Self.check { error, capacity in
                        rune_gl_surface_upload(handle, UInt64(key), token, Int32(picture.width), Int32(picture.height),
                                               Int32(picture.format.rawValue), y.baseAddress, y.count, uv.baseAddress, uv.count,
                                               error, capacity)
                    }
                    return true
                }) == true { return }
            }
            let uploader = try uploader(for: key)
            var source = RuneWinPlaneCopy(uploader: uploader.handle, texture: picture.texture,
                                           width: picture.width, height: picture.height, interop: directSharedCopy ? 1 : 0,
                                           transferred_on_gpu: 0)
            try Self.check { error, capacity in
                rune_gl_surface_copy_nv12(handle, UInt64(key), token, Int32(picture.width), Int32(picture.height),
                                          Int32(picture.format.rawValue), rune_win_plane_copy_gl, &source, error, capacity)
            }
            return
        }
        #endif
        if case .shared(let shared) = frame.source {
            guard frame.size == shared.texture.size, frame.format == shared.texture.format else {
                throw NativeSurfaceError.importFailed("shared surface metadata does not match its source")
            }
            if directSharedCopy {
                let uploader = frame.format.isBiplanar ? try uploader(for: key) : nil
                if try shared.copyOnGPU(renderer: handle, key: UInt64(key), token: token, standalone: false,
                                       uploader: uploader) { return }
            }
            if frame.format == .bgra {
                try shared.withSnapshot(gpuCopy: false) { snapshot in
                    try Self.check { error, capacity in
                        rune_gl_surface_copy_rgba(handle, UInt64(key), token, Int32(frame.size.0), Int32(frame.size.1),
                                                  rune_win_shared_upload_gl, UnsafeMutableRawPointer(snapshot), error, capacity)
                    }
                }
                return
            }
        }
        #endif
        let planes = try frame.bytePlanes()
        let chroma = planes.count > 1 ? planes[1] : Data()
        try planes[0].withUnsafeBytes { (first: UnsafeRawBufferPointer) in
            try chroma.withUnsafeBytes { (second: UnsafeRawBufferPointer) in
                try Self.check { error, capacity in
                    if case .bytes = frame.source {
                        return withGLSurfaceUpdate(previous: previous, dirty: dirty) { update in
                            rune_gl_surface_upload_regions(handle, UInt64(key), token,
                                Int32(frame.size.0), Int32(frame.size.1), Int32(frame.format.rawValue),
                                first.bindMemory(to: UInt8.self).baseAddress, first.count,
                                second.bindMemory(to: UInt8.self).baseAddress, second.count, update, error, capacity)
                        }
                    }
                    return rune_gl_surface_upload(handle, UInt64(key), token, Int32(frame.size.0), Int32(frame.size.1),
                                           Int32(frame.format.rawValue), first.bindMemory(to: UInt8.self).baseAddress, first.count,
                                           second.bindMemory(to: UInt8.self).baseAddress, second.count, error, capacity)
                }
            }
        }
    }

    internal static func prepare(_ draw: SurfaceDraw, frame: NativeSurfaceVideoFrame, mirrored: Bool,
                                srgbBlend: Bool, token: UInt64, punch: Bool = false) -> RuneGLSurfaceDraw {
        // Desktop GL obtains the active layer dimensions at the actual draw call.
        var groups = draw.glUniforms(frame: frame, mirrored: mirrored, srgbBlend: srgbBlend, width: 0, height: 0)
        // Negative format is a draw-only mask. Preserve the shared uniform ABI.
        if punch { groups[7].x = -1 }
        var result = RuneGLSurfaceDraw()
        result.key = UInt64(draw.surface.key)
        result.version = token
        result.before_instance = draw.beforeInstance
        let hdr = SurfaceHDR.uniform(transfer: frame.color.transfer, peakNits: frame.hdrPeakNits, headroom: 1)
        result.hdr = (hdr.x, hdr.y, hdr.z, hdr.w)
        withUnsafeMutableBytes(of: &result.uniforms) { dst in groups.withUnsafeBytes { dst.copyMemory(from: $0) } }
        return result
    }

    /// Most frames simply enqueue a fence. An explicit timing observer needs its
    /// completion callback even if this is the last frame before the host sleeps.
    func didSubmit() {
        guard !participants.isEmpty else { return }
        let sample = timer?.end()
        let at = ContinuousClock.now
        let frames = participants
        participants.removeAll(keepingCapacity: true)
        for (surface, id) in frames { surface.report(FrameTiming(frameId: id, submittedAt: at)) }
        #if os(Windows)
        if !attemptedWorker {
            attemptedWorker = true
            completionWorker = rune_win_gl_completion_create()
        }
        if let worker = completionWorker, let fence = rune_gl_submit_fence(handle) {
            let retained = Unmanaged.passRetained(Completion(at: at, frames: frames, sample: sample))
            let queued = rune_win_gl_completion_submit(worker, fence, retained.toOpaque()) { pointer, completed in
                guard let pointer else { return }
                let submission = Unmanaged<Completion>.fromOpaque(pointer).takeRetainedValue()
                if completed != 0 { submission.finish() }
            }
            if queued != 0 { return }
            retained.release()
            pending.append(Submission(fence: fence, at: at, frames: frames, sample: sample))
            reap(wait: true)
            return
        }
        #elseif os(Linux) || os(Android)
        let retained = Unmanaged.passRetained(Completion(at: at, frames: frames, sample: sample,
                                                         held: externalFrames, leases: images.takeLeases()))
        let borrowed = !externalFrames.isEmpty
        externalFrames.removeAll(keepingCapacity: true)
        let queued = rune_gl_completion_submit(completionWorker, retained.toOpaque()) { pointer, completed in
            guard let pointer else { return }
            let submission = Unmanaged<Completion>.fromOpaque(pointer).takeRetainedValue()
            if completed != 0 { submission.finish() }
        }
        if queued == 0 {
            if borrowed { rune_gl_surface_finish_borrowed(handle) }
            retained.release()
            for (surface, _) in frames { surface.setLastError("Cannot submit the GL completion fence") }
        }
        #endif
        #if !(os(Linux) || os(Android))
        guard let fence = rune_gl_surface_fence(handle) else { return }
        pending.append(Submission(fence: fence, at: at, frames: frames, sample: sample))
        reap(wait: frames.contains { $0.surface.isObserved } || pending.count >= 8)
        #endif
    }

    #if os(Linux) || os(Android)
    var needsCompletionPoll: Bool { rune_gl_completion_needs_poll(completionWorker) != 0 }
    func pollCompletions() -> Bool { rune_gl_completion_poll(completionWorker) != 0 }
    #endif

    func trimUnused() {
        bytePool.trimUnused(generation: frameGeneration, shown: Set(residents.keys)) { [handle] key, token in
            rune_gl_surface_trim_slot(handle, UInt64(key), token)
        }
        #if os(Windows)
        for resident in residents.values {
            resident.surface.windowsSources.trimIdle()
        }
        #endif
    }

    func close() {
        #if os(Windows)
        rune_win_gl_completion_destroy(completionWorker, 0)
        completionWorker = nil
        planeUploaders.removeAll()
        rune_win_shared_trim()
        #elseif os(Linux) || os(Android)
        rune_gl_completion_destroy(completionWorker, 0)
        images.clear()
        externalFrames.removeAll()
        completionWorker = nil
        #endif
        #if !(os(Linux) || os(Android))
        reap(wait: true)
        #endif
        timer?.close()
    }

    func abandon() {
        timer?.close(contextLost: true)
        #if os(Windows)
        rune_win_gl_completion_destroy(completionWorker, 1)
        completionWorker = nil
        planeUploaders.removeAll()
        rune_win_shared_trim()
        #elseif os(Linux) || os(Android)
        rune_gl_completion_destroy(completionWorker, 1)
        images.clear()
        externalFrames.removeAll()
        completionWorker = nil
        #endif
        #if !(os(Linux) || os(Android))
        pending.removeAll()
        #endif
    }

    #if !(os(Linux) || os(Android))
    private func reap(wait: Bool) {
        while let first = pending.first {
            let completed = rune_gl_surface_wait(handle, first.fence, wait ? 1 : 0)
            if completed == 0 { return }
            rune_gl_surface_fence_free(handle, first.fence)
            pending.removeFirst()
            guard completed > 0 else { continue } // context/device lost; no successful completion to report
            let at = ContinuousClock.now
            let times = first.sample?.interval()
            for (surface, id) in first.frames {
                surface.report(FrameTiming(frameId: id, submittedAt: first.at, completedAt: at,
                                           gpuStartSeconds: times?.start, gpuEndSeconds: times?.end))
            }
        }
    }
    #endif
}
#endif
