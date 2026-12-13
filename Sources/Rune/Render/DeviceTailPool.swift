// crates/rune-render/src/upload/tail_pool.rs
import Foundation

/// Texture readers can outlive the last image or be using a different window
/// on the same device. Never reclaim occupied pixels until their last command
/// finishes. Appending to a previously unused part of a page is always safe.
final class DeviceTailReaders: @unchecked Sendable {
    private let uses = MetalResourceUseCounter()
    private let lock = NSLock()
    private var fenced = true

    var idle: Bool { uses.activeCount == 0 && lock.withLock { fenced } }
    func capture() -> SharedTextureFence { uses.captureFence(completionOnly: true) }
    func complete(_ fence: inout SharedTextureFence) -> Bool {
        lock.withLock { fenced } && fence.advance(signaled: nil, idle: uses.activeCount == 0)
    }

    fileprivate func take(_ slot: SharedTextureFence.Slot) { uses.beginUse(slot) }
    fileprivate func drop() { uses.endUse() }
    fileprivate func invalidate() { lock.withLock { fenced = false } }
}

final class DeviceTailRead: Sendable {
    private let readers: [DeviceTailReaders]
    private let slot = SharedTextureFence.Slot()

    convenience init?(_ bindings: ImageTextureBindings?) {
        guard let bindings, !bindings.sharedTailReaders.isEmpty else { return nil }
        self.init(readers: Array(bindings.sharedTailReaders.values))
    }

    init(readers: [DeviceTailReaders]) {
        self.readers = readers
        for reader in readers { reader.take(slot) }
    }

    /// A missing GPU fence cannot prove a read has finished. Avoid recycling
    /// this page's individual slots. Its whole texture still retires normally.
    func invalidate() { for reader in readers { reader.invalidate() } }

    deinit {
        slot.finish()
        for reader in readers { reader.drop() }
    }
}

/// One little mip with its original logical footprint and a separate,
/// block-aligned copy footprint. The page metadata includes transfer and alpha.
struct DeviceTailTile: Sendable {
    let meta: TailPageMeta
    let level: Int
    let size: SIMD2<UInt32>
    let plan: ImageTexturePlan
    let bytes: [UInt8]

    var copySize: SIMD2<UInt32> { plan.isBlockNative ? meta.aligned(size.x, size.y) : size }
    var rowBytes: Int {
        if let block = plan.block { return Int(copySize.x / block.blockDimensions.width) * 16 }
        return Int(copySize.x) * 4
    }

    init?(_ payload: GpuUploadPayload, requested: Int?, features: GpuRequiredFeatures, limit: UInt32) {
        guard let level = requested ?? ImageResidency.firstTailLevel(
            baseSize: payload.size, mipCount: payload.mipCount)?.level,
              (0..<payload.mipCount).contains(level) else { return nil }
        let dims = ImageTextureInput.queued(payload).dimensions(level)
        guard dims.x > 0, dims.y > 0, ImageResidency.isBudgetTailLevel(dims.x, dims.y) else { return nil }
        self.level = level
        size = dims
        if let info = payload.blockInfo {
            guard info.format.isValid else { return nil }
            meta = .block(format: info.format, srgb: info.srgb, premultiplied: info.premultiplied)
        } else {
            guard !payload.isBlocks else { return nil }
            meta = .rgba8
        }
        guard meta.size.x <= limit, meta.size.y <= limit else { return nil }
        plan = ImageTexturePlan(deviceTail: meta, features: features)
        let mip = payload.isBlocks
            ? (plan.isBlockNative ? payload.blockLevel(level) : payload.decodeBlockLevelRGBA(level))
            : payload.rgbaMip(level)
        guard let mip, mip.width == dims.x, mip.height == dims.y,
              mip.bytes.count == plan.levelBytes(dims) else { return nil }
        bytes = mip.bytes
    }
}

/// One device-local fixed-size atlas for warm tails. Users receive only
/// completed writes. Metadata locking never encloses a GPU call.
final class DeviceTailPool: @unchecked Sendable {
    private final class Page: @unchecked Sendable {
        let meta: TailPageMeta
        let texture: UploadedImageTexture
        let writeLock = NSLock()
        var slots: TailShelfAllocator
        var live = 1
        var pending: [(slot: SIMD3<UInt32>, fence: SharedTextureFence)] = []
        var id: UInt64 { texture.sourceId }

        init(meta: TailPageMeta, slots: TailShelfAllocator, texture: UploadedImageTexture) {
            self.meta = meta
            self.slots = slots
            self.texture = texture
        }

        func free(_ slot: SIMD3<UInt32>) {
            slots.free(meta, slot.x, slot.y, slot.z, meta.size.x)
        }

        func reclaim() {
            guard !pending.isEmpty, let readers = texture.tailReaders else { return }
            for index in pending.indices.reversed() where readers.complete(&pending[index].fence) {
                free(pending.remove(at: index).slot)
            }
        }

        func retire(_ slot: SIMD3<UInt32>) {
            reclaim()
            guard let readers = texture.tailReaders else { return }
            var fence = readers.capture()
            if readers.complete(&fence) { free(slot) }
            else { pending.append((slot, fence)) }
        }

        func allocate(_ size: SIMD2<UInt32>) -> SIMD2<UInt32>? {
            guard let (x, y) = slots.allocate(meta, size.x, size.y, meta.size.x, meta.size.y) else { return nil }
            live += 1
            return SIMD2(x, y)
        }
    }

    private final class Lease: @unchecked Sendable {
        private weak var pool: DeviceTailPool?
        private let id: UInt64
        private let slot: SIMD3<UInt32>
        #if DEBUG
        private let coordinator = ImageResidency.testCoordinator
        #endif

        init(pool: DeviceTailPool, page: Page, origin: SIMD2<UInt32>, width: UInt32) {
            self.pool = pool
            id = page.id
            slot = SIMD3(origin.x, origin.y, width)
        }

        deinit {
            #if DEBUG
            ImageResidency.$testCoordinator.withValue(coordinator) { pool?.free(id, slot) }
            #else
            pool?.free(id, slot)
            #endif
        }
    }

    private let key: UInt64
    private let limit: UInt32
    private let writer: any ImageTextureWriter
    private let lock = NSLock()
    private var pages: [Page] = []
    private var closed = false

    init(deviceKey: UInt64, maxTextureDim: UInt32, writer: any ImageTextureWriter) {
        key = deviceKey
        limit = maxTextureDim
        self.writer = writer
    }

    func clear() {
        let retired = lock.withLock {
            closed = true
            defer { pages = [] }
            return pages
        }
        withExtendedLifetime(retired) { ImageResidency.evictDeviceTails(key) }
    }

    private func free(_ pageID: UInt64, _ slot: SIMD3<UInt32>) {
        let retired = lock.withLock { () -> Page? in
            guard let i = pages.firstIndex(where: { $0.id == pageID }) else { return nil }
            let page = pages[i]
            page.live -= 1
            if page.live == 0 {
                pages.swapAt(i, pages.count - 1)
                return pages.removeLast()
            }
            page.retire(slot)
            return nil
        }
        if let retired { ImageResidency.unregisterDeviceTailPage(deviceKey: key, pageID: retired.id) }
    }

    func publish(_ payload: GpuUploadPayload, requested: Int? = nil, worker: Int,
                 alive: GpuImageLifetime, disabled: GpuRequiredFeatures) -> Bool {
        guard alive.isLive, payload.isAlive else { return false }
        if let requested {
            if payload.hasLiveTailLevel(key, requested) { return true }
        } else if payload.hasLiveTail(key) { return true }
        guard let tile = DeviceTailTile(payload, requested: requested,
                                        features: writer.features.subtracting(disabled), limit: limit) else { return false }
        let reserved = lock.withLock { () -> (Page, SIMD2<UInt32>)? in
            // Pack the fullest page first so overflow pages can drain.
            let candidates = pages.filter { page in
                guard page.meta == tile.meta, page.texture.plan.block == tile.plan.block else { return false }
                page.reclaim()
                return true
            }
            for page in candidates.sorted(by: { $0.live > $1.live }) {
                if let point = page.allocate(tile.size) { return (page, point) }
            }
            return nil
        }
        let page: Page
        let origin: SIMD2<UInt32>
        if let (existing, slot) = reserved {
            page = existing
            origin = slot
            let written = page.writeLock.withLock {
                writer.encodeDeviceTail(tile, origin: slot, target: page.texture, worker: worker) != nil
            }
            guard written else {
                free(page.id, SIMD3(slot.x, slot.y, tile.size.x))
                return false
            }
        } else {
            guard !lock.withLock({ closed }) else { return false }
            var slots = TailShelfAllocator()
            let size = tile.meta.size
            guard let (x, y) = slots.allocate(tile.meta, tile.size.x, tile.size.y, size.x, size.y) else { return false }
            origin = SIMD2(x, y)
            guard let view = writer.encodeDeviceTail(tile, origin: origin, target: nil, worker: worker) else { return false }
            let id = UploadSerial.next()
            let bytes = UInt64(tile.plan.levelBytes(size))
            let texture = UploadedImageTexture(deviceKey: key, sourceId: id, generation: id, plan: tile.plan,
                                               logicalBytes: bytes, views: [view], tailReaders: DeviceTailReaders())
            page = Page(meta: tile.meta, slots: slots, texture: texture)
            // Registration precedes insertion so racing teardown can never
            // leave the ledger holding a page after this writer has closed.
            ImageResidency.registerDeviceTailPage(deviceKey: key, pageID: id, bytes: bytes)
            let added = lock.withLock {
                if closed { return false }
                pages.append(page)
                return true
            }
            if !added {
                ImageResidency.unregisterDeviceTailPage(deviceKey: key, pageID: id)
                return false
            }
        }
        let lease = Lease(pool: self, page: page, origin: origin, width: tile.size.x)
        guard alive.isLive, payload.isAlive else { return false }
        return payload.publishTail(PublishedTail(
            deviceKey: key, generation: payload.generation, level: tile.level, pageID: page.id,
            pageSize: tile.meta.size, rect: SIMD4(origin.x, origin.y, tile.size.x, tile.size.y),
            meta: tile.meta, gamut: payload.gamut, pageTexture: page.texture, lease: lease, lifetime: alive))
    }
}
