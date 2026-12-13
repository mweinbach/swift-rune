import Foundation
import RuneRef

/// A shared texture outlives any one display of its small mip levels. The
/// device owns the lifetime token and each published region owns its lease.
public struct SharedTailPageRef: Sendable {
    public let deviceKey: UInt64
    public let tailPageID: UInt64
    public let texture: GpuImageHandle
    weak var lifetime: GpuImageLifetime?

    public var isLive: Bool { lifetime?.isLive == true }

    public init(deviceKey: UInt64, tailPageID: UInt64, texture: GpuImageHandle, lifetime: GpuImageLifetime) {
        self.deviceKey = deviceKey
        self.tailPageID = tailPageID
        self.texture = texture
        self.lifetime = lifetime
    }
}

public struct PublishedTail: Sendable {
    public let generation: UInt64
    public let level: Int
    public let pageSize: SIMD2<UInt32>
    public let rect: SIMD4<UInt32>
    public let meta: TailPageMeta
    public let gamut: ColorGamut
    public let lease: any Sendable
    let page: SharedTailPageRef

    public var deviceKey: UInt64 { page.deviceKey }
    public var pageID: UInt64 { page.tailPageID }
    public var pageTexture: GpuImageHandle { page.texture }
    public var isLive: Bool { page.isLive }

    public init(deviceKey: UInt64, generation: UInt64, level: Int, pageID: UInt64,
                pageSize: SIMD2<UInt32>, rect: SIMD4<UInt32>, meta: TailPageMeta,
                gamut: ColorGamut, pageTexture: GpuImageHandle, lease: any Sendable,
                lifetime: GpuImageLifetime) {
        self.generation = generation
        self.level = level
        self.pageSize = pageSize
        self.rect = rect
        self.meta = meta
        self.gamut = gamut
        self.lease = lease
        page = SharedTailPageRef(deviceKey: deviceKey, tailPageID: pageID,
                                 texture: pageTexture, lifetime: lifetime)
    }
}

public struct TailShelfAllocator: Sendable {
    private var shelves = ImageShelfAllocator()

    public init() {}

    public mutating func allocate(_ meta: TailPageMeta, _ w: UInt32, _ h: UInt32,
                                  _ pageW: UInt32, _ pageH: UInt32) -> (UInt32, UInt32)? {
        guard w > 0, h > 0, w <= pageW, h <= pageH,
              pageW <= .max - 16, pageH <= .max - 16 else { return nil }
        let size = meta.aligned(w, h)
        return shelves.allocShelf(w: size.x, h: size.y, pageWidth: pageW, pageHeight: pageH)
    }

    public mutating func free(_ meta: TailPageMeta, _ x: UInt32, _ y: UInt32,
                              _ w: UInt32, _ pageW: UInt32) {
        guard w > 0, w <= pageW, pageW <= .max - 16 else { return }
        let width = meta.aligned(w, 1).x
        guard width <= pageW, x <= pageW - width else { return }
        shelves.free(isShelf: true, x: x, y: y, w: width, pageWidth: pageW)
    }
}

/// Publication uses its own lock so releasing a region (which can free a
/// native texture or call the pool) never holds the slot's head lock.
final class ImageTailRegistry: @unchecked Sendable {
    private struct Key: Hashable {
        var device: UInt64
        var generation: UInt64
        var level: Int
    }

    private let lock = NSLock()
    private var tails: [PublishedTail] = []
    private var inFlight: Set<Key> = []

    private func live<R>(dropping drop: (PublishedTail) -> Bool = { _ in false }, _ body: () -> R) -> R {
        var retired: [PublishedTail] = []
        let result = lock.withLock {
            for index in tails.indices.reversed() {
                if !tails[index].isLive || drop(tails[index]) {
                    retired.append(tails.remove(at: index))
                }
            }
            return body()
        }
        withExtendedLifetime(retired) {}
        return result
    }

    func publish(_ item: PublishedTail) -> Bool {
        live(dropping: {
            $0.deviceKey == item.deviceKey && ($0.generation != item.generation || $0.level == item.level)
        }) {
            inFlight.remove(Key(device: item.deviceKey, generation: item.generation, level: item.level))
            guard item.isLive else { return false }
            tails.append(item)
            return true
        }
    }

    func snapshot() -> [PublishedTail] { live { tails } }

    func get(_ device: UInt64?, generation: UInt64, level: Int? = nil) -> PublishedTail? {
        live {
            tails.lazy.filter {
                (device == nil || $0.deviceKey == device) && $0.generation == generation
                    && (level == nil || $0.level == level)
            }.min { $0.level < $1.level }
        }
    }

    func begin(_ device: UInt64, generation: UInt64, level: Int) -> Bool {
        live {
            guard !tails.contains(where: {
                $0.deviceKey == device && $0.generation == generation && $0.level == level
            }) else { return false }
            return inFlight.insert(Key(device: device, generation: generation, level: level)).inserted
        }
    }

    func cancel(_ device: UInt64, generation: UInt64, level: Int) {
        _ = lock.withLock { inFlight.remove(Key(device: device, generation: generation, level: level)) }
    }

    func evict(_ device: UInt64) {
        live(dropping: { $0.deviceKey == device }) {
            inFlight = inFlight.filter { $0.device != device }
        }
    }
}

extension SharedTailPageRef {
    var binding: SIMD2<UInt64> { SIMD2(deviceKey, tailPageID) }
}

extension PublishedTail {
    func copy(generation: UInt64) -> Self? {
        guard let lifetime = page.lifetime, lifetime.isLive else { return nil }
        return PublishedTail(deviceKey: deviceKey, generation: generation, level: level, pageID: pageID,
                             pageSize: pageSize, rect: rect, meta: meta, gamut: gamut, pageTexture: pageTexture,
                             lease: lease, lifetime: lifetime)
    }

    func canBind(limit: UInt32) -> Bool {
        // Renderer-provided pages may originate in another library. Reject
        // out-of-range rectangles before constructing float texture edges.
        isLive && pageSize == meta.size && rect.z > 0 && rect.w > 0
            && rect.z <= limit && rect.w <= limit
            && rect.z <= pageSize.x && rect.w <= pageSize.y
            && rect.x <= pageSize.x - rect.z && rect.y <= pageSize.y - rect.w
    }
}

extension ImagePage {
    init(shared: PublishedTail) {
        self.init(tail: shared.meta, retainCPU: false)
        sharedTailRef = shared.page
        pendingAdopt = true
    }

    func binds(_ tail: PublishedTail) -> Bool {
        isActive && tailMeta == tail.meta && sharedTailRef?.binding == tail.page.binding &&
            sharedTailRef?.isLive == true
    }
}
