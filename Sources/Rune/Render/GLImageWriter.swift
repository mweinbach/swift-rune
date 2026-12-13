#if canImport(CRuneGL)
import CRuneGL
import Foundation
import RuneRef

/// GL deletes are issued on a thread with a current context. Dropping the
/// last CachedImage is safe from decoding, presentation or arbitrary threads.
private final class GLImageNames: @unchecked Sendable {
    private let lock = NSLock()
    private var live: Set<UInt32> = []
    private var retired: [UInt32] = []
    private var closed = false

    func remember(_ name: UInt32) {
        lock.withLock { if !closed { live.insert(name) } }
    }

    func retire(_ name: UInt32) {
        lock.withLock {
            if live.remove(name) != nil { retired.append(name) }
        }
    }

    func drain(_ writer: OpaquePointer, final: Bool = false) {
        let names: [UInt32] = lock.withLock {
            if final {
                closed = true
                retired.append(contentsOf: live)
                live = []
            }
            defer { retired = [] }
            return retired
        }
        if !names.isEmpty {
            names.withUnsafeBufferPointer { rune_gl_image_delete(writer, $0.baseAddress, $0.count) }
        }
    }
}

private final class GLImageTexture: Sendable {
    let name: UInt32
    private let owner: GLImageNames
    init(_ name: UInt32, owner: GLImageNames) {
        self.name = name
        self.owner = owner
        owner.remember(name)
    }
    deinit { owner.retire(name) }
}

/// Each worker has a private EGL or WGL context in the window's share group.
/// The drawing thread owns slot zero and never waits for an upload to finish.
final class GLImageWriter: ImageTextureWriter, @unchecked Sendable {
    let features: GpuRequiredFeatures
    private let owner: OpaquePointer
    private let renderer: OpaquePointer
    private var reading: [(UnsafeMutableRawPointer, DeviceTailRead)] = []
    private let workers: [OpaquePointer]
    // Each slot is exclusively checked out for its whole callback.
    private final class BatchState { var active = false }
    private let batches = [BatchState(), BatchState()]
    private let names = GLImageNames()
    var workerCount: Int { workers.count }

    init?(handle: OpaquePointer, allowWorkers: Bool) {
        guard let base = rune_gl_image_writer_create(handle, 0) else { return nil }
        owner = base
        renderer = handle
        let formats = rune_gl_image_compression(base)
        var available: GpuRequiredFeatures = []
        if formats & 1 != 0 { available.insert(.textureCompressionBC) }
        if formats & 2 != 0 { available.insert(.textureCompressionASTC) }
        features = available
        workers = allowWorkers ? (0..<2).compactMap { _ in rune_gl_image_writer_create(handle, 1) } : []
    }

    deinit {
        for worker in workers { rune_gl_image_writer_destroy(worker) }
        rune_gl_image_writer_destroy(owner)
    }

    /// The owner context is the sole consumer. Poll without stalling it,
    /// even if upload threads are busy in other contexts in its share group.
    private func collectTailReads(final: Bool) {
        reading.removeAll { fence, read in
            let state = rune_gl_surface_wait(renderer, fence, 0)
            guard state != 0 || final else { return false }
            if state != 1 { read.invalidate() }
            rune_gl_surface_fence_free(renderer, fence)
            return true
        }
    }

    func submitted(_ read: DeviceTailRead?) {
        collectTailReads(final: false)
        guard let read else { return }
        guard reading.count < 64, let fence = rune_gl_submit_fence(renderer) else {
            read.invalidate()
            return
        }
        reading.append((fence, read))
    }

    func collect(final: Bool = false) {
        collectTailReads(final: final)
        guard rune_gl_image_writer_enter(owner) != 0 else { return }
        names.drain(owner, final: final)
        _ = rune_gl_image_writer_leave(owner)
    }

    private static func format(_ plan: ImageTexturePlan) -> UInt32? {
        switch plan.block {
        case .none: return 0
        case .bc7: return plan.srgb ? 0x8E8D : 0x8E8C
        case .astc(let w, let h):
            guard let index = BlockFormat.astcFootprints.firstIndex(where: { $0 == (w, h) }) else { return nil }
            return (plan.srgb ? 0x93D0 : 0x93B0) + UInt32(index)
        }
    }

    /// Up to sixteen warm chains share one worker-context handoff. The
    /// caller publishes none until the context has completed the batch.
    func submitImageBatch(worker: Int, _ encode: () -> Void) -> Bool {
        guard workers.indices.contains(worker), !batches[worker].active,
              rune_gl_image_writer_enter(workers[worker]) != 0 else { return false }
        batches[worker].active = true
        encode()
        batches[worker].active = false
        let ready = rune_gl_image_writer_leave(workers[worker]) != 0
        if ready { ImageUploadSubmissions.shared.note() }
        return ready
    }

    func encode(_ input: ImageTextureInput, plan: ImageTexturePlan, worker: Int?,
                halfWritten: (@Sendable () -> Void)?, shouldContinue: () -> Bool) -> [any Sendable]? {
        let writer: OpaquePointer
        if let worker {
            guard workers.indices.contains(worker) else { return nil }
            writer = workers[worker]
        } else { writer = owner }
        let batched = worker.map { batches[$0].active } ?? false
        guard let format = Self.format(plan), batched || rune_gl_image_writer_enter(writer) != 0 else { return nil }
        var left = batched
        defer { if !left { _ = rune_gl_image_writer_leave(writer) } }
        names.drain(writer)
        var views = [GLImageTexture]()
        for level in plan.levels {
            guard shouldContinue() else { return nil }
            let view: GLImageTexture? = input.withLevel(level, plan: plan) { size, data in
                guard let ptr = data.bindMemory(to: UInt8.self).baseAddress,
                      let width = Int32(exactly: size.x), let height = Int32(exactly: size.y) else { return nil }
                let split = halfWritten != nil && level == plan.levels.lowerBound && format == 0 && height > 1
                let rows = split ? height / 2 : height
                let firstBytes = split ? Int(width) * Int(rows) * 4 : data.count
                let name = rune_gl_image_write(writer, 0, format, plan.srgb ? 1 : 0, width, height,
                                               0, rows, ptr, firstBytes)
                guard name != 0 else { return nil }
                let view = GLImageTexture(name, owner: names)
                ImageUploadThreadCounters.increment(\.texturesCreated)
                ImageUploadThreadCounters.increment(\.textureWrites)
                if split {
                    halfWritten?()
                    guard shouldContinue(),
                          rune_gl_image_write(writer, name, 0, plan.srgb ? 1 : 0, width, height, rows, height - rows,
                                              ptr.advanced(by: firstBytes), data.count - firstBytes) == name
                    else { return nil }
                    ImageUploadThreadCounters.increment(\.textureWrites)
                }
                return view
            }
            guard let view else { return nil }
            views.append(view)
        }
        left = true
        guard batched || rune_gl_image_writer_leave(writer) != 0 else { return nil }
        return views
    }

    func encodeDeviceTail(_ tile: DeviceTailTile, origin: SIMD2<UInt32>,
                          target: UploadedImageTexture?, worker: Int) -> (any Sendable)? {
        guard workers.indices.contains(worker), let format = Self.format(tile.plan) else { return nil }
        let writer = workers[worker]
        guard rune_gl_image_writer_enter(writer) != 0 else { return nil }
        var left = false
        defer { if !left { _ = rune_gl_image_writer_leave(writer) } }
        names.drain(writer)
        let view: GLImageTexture
        let size = tile.meta.size
        if let target {
            guard let bound: GLImageTexture = target.view(0) else { return nil }
            view = bound
        } else {
            // GL permits an undefined allocation, but no atlas hole should
            // contain stale storage if the window samples beyond its slot.
            let zeros = [UInt8](repeating: 0, count: tile.plan.levelBytes(size))
            let name = zeros.withUnsafeBufferPointer {
                rune_gl_image_write(writer, 0, format, tile.plan.srgb ? 1 : 0,
                                    Int32(size.x), Int32(size.y), 0, Int32(size.y), $0.baseAddress, $0.count)
            }
            guard name != 0 else { return nil }
            view = GLImageTexture(name, owner: names)
            ImageUploadThreadCounters.increment(\.texturesCreated)
        }
        let wrote = tile.bytes.withUnsafeBufferPointer {
            rune_gl_image_write_region(writer, view.name, format, Int32(size.x), Int32(size.y),
                                       Int32(origin.x), Int32(origin.y), Int32(tile.copySize.x),
                                       Int32(tile.copySize.y), $0.baseAddress, $0.count)
        }
        left = true
        guard rune_gl_image_writer_leave(writer) != 0, wrote != 0 else { return nil }
        ImageUploadThreadCounters.increment(\.textureWrites)
        return view
    }

    func encodeTail(_ tail: NativeImageTail, plan: ImageTexturePlan) -> (any Sendable)? {
        guard let format = Self.format(plan), format != 0,
              let bytes = tail.packedLevel(), rune_gl_image_writer_enter(owner) != 0 else { return nil }
        names.drain(owner)
        let name = bytes.withUnsafeBufferPointer { data in
            rune_gl_image_write(owner, 0, format, plan.srgb ? 1 : 0, Int32(tail.meta.size.x),
                                Int32(tail.meta.size.y), 0, Int32(tail.meta.size.y), data.baseAddress, data.count)
        }
        let left = rune_gl_image_writer_leave(owner) != 0
        guard name != 0 else { return nil }
        let view = GLImageTexture(name, owner: names)
        guard left else { return nil }
        ImageUploadThreadCounters.increment(\.texturesCreated)
        ImageUploadThreadCounters.increment(\.textureWrites)
        return view
    }

    func encodeViews(_ table: ImageTextureBindings, into result: inout [RuneGLImageView], incremental: Bool) {
        func entry(_ i: Int) -> RuneGLImageView {
            guard let binding = table.views[i], let view = binding.texture.view(binding.level, as: GLImageTexture.self) else {
                return RuneGLImageView()
            }
            return RuneGLImageView(texture: view.name, linear: binding.texture.plan.srgb ? 0 : 1)
        }
        if incremental, result.count == table.views.count {
            for i in table.changed where result.indices.contains(i) { result[i] = entry(i) }
        } else {
            result = table.views.indices.map(entry)
        }
    }
}
#endif
