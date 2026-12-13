import Foundation
import RuneRef

/// Match each of the fourteen ASTC footprints and the transfer bit to the
/// backend's native compressed format. Invalid footprints are never uploaded.
public func blockGpuFormat(_ format: BlockFormat, srgb: Bool) -> GpuTextureFormat? {
    switch format {
    case .bc7:
        return srgb ? .bc7RgbaUnormSrgb : .bc7RgbaUnorm
    case let .astc(w, h):
        guard let block = GpuASTCBlock.allCases.first(where: {
            $0.dimensions.width == UInt32(w) && $0.dimensions.height == UInt32(h)
        }) else { return nil }
        return .astc(block: block, channel: srgb ? .unormSrgb : .unorm)
    }
}

/// Padding the largest level must not change the block grid of any smaller
/// level. Otherwise one mip cannot be reinterpreted as a view into the chain.
public func allMipBlockGridsMatch(_ logical: SIMD2<UInt32>, _ physical: SIMD2<UInt32>,
                                  mipCount: UInt32, bw: UInt32, bh: UInt32) -> Bool {
    guard bw > 0, bh > 0 else { return false }
    for level in 0..<min(mipCount, 32) {
        let lx = max(1, logical.x >> level), ly = max(1, logical.y >> level)
        let px = max(1, physical.x >> level), py = max(1, physical.y >> level)
        if (lx - 1) / bw != (px - 1) / bw || (ly - 1) / bh != (py - 1) / bh { return false }
    }
    return true
}

/// A queued upload owns bytes only. A synchronous upload holds an atlas
/// snapshot until the complete chain can be acknowledged in one operation.
enum ImageTextureInput: Sendable {
    case queued(GpuUploadPayload)
    case decoded(DecodedImage)

    var size: SIMD2<UInt32> {
        switch self {
        case .queued(let payload): payload.size
        case .decoded(let image): SIMD2(image.width, image.height)
        }
    }

    var mipCount: Int {
        switch self {
        case .queued(let payload): payload.mipCount
        case .decoded(let image): image.mipCount
        }
    }

    var blockInfo: BlockUploadInfo? {
        switch self {
        case .queued(let payload): payload.blockInfo
        case .decoded(let image): image.blockInfo
        }
    }

    /// A block image with fallback disabled must never expand into a dense
    /// temporary. Native paths borrow the original bytes without decoding.
    func withLevel<T>(_ level: Int, plan: ImageTexturePlan,
                      body: (SIMD2<UInt32>, UnsafeRawBufferPointer) -> T?) -> T? {
        guard plan.levels.contains(level) else { return nil }
        let size = dimensions(level)
        let expected = plan.levelBytes(size)
        guard expected > 0 else { return nil }
        func consume(_ w: UInt32, _ h: UInt32, _ data: Data) -> T? {
            guard data.count == expected && size == SIMD2(w, h) else { return nil }
            return data.withUnsafeBytes { body(size, $0) }
        }
        if let block = blockInfo {
            guard plan.isBlockNative || UInt64(expected) <= block.maxAlloc else { return nil }
            let mip: (width: UInt32, height: UInt32, bytes: [UInt8])?
            switch self {
            case .queued(let payload):
                mip = plan.isBlockNative ? payload.blockLevel(level) : payload.decodeBlockLevelRGBA(level)
            case .decoded(let image):
                if plan.isBlockNative { mip = image.blockLevel(level) }
                else { mip = try? image.blocks?.decodeRaw(level) }
            }
            guard let mip, size == SIMD2(mip.width, mip.height), mip.bytes.count == expected else { return nil }
            return mip.bytes.withUnsafeBytes { body(size, $0) }
        }
        switch self {
        case .queued(let payload): return payload.withRGBAMip(level, consume) ?? nil
        case .decoded(let image): return image.withMip(level, consume) ?? nil
        }
    }

    func dimensions(_ level: Int) -> SIMD2<UInt32> {
        SIMD2(max(1, size.x >> level), max(1, size.y >> level))
    }
}

struct ImageTexturePlan: Sendable {
    let levels: Range<Int>
    let format: GpuTextureFormat
    let block: BlockFormat?
    let srgb: Bool
    var isBlockNative: Bool { block != nil }

    init(deviceTail meta: TailPageMeta, features: GpuRequiredFeatures) {
        levels = 0..<1
        switch meta {
        case .rgba8:
            format = .rgba8UnormSrgb
            srgb = true
            block = nil
        case let .block(type, transfer, _):
            srgb = transfer
            if features.contains(type.isBC7 ? .textureCompressionBC : .textureCompressionASTC),
               let target = blockGpuFormat(type, srgb: transfer) {
                format = target
                block = type
            } else {
                format = transfer ? .rgba8UnormSrgb : .rgba8Unorm
                block = nil
            }
        }
    }

    init?(tail: NativeImageTail, features: GpuRequiredFeatures, limit: UInt32) {
        guard tail.meta.size.x <= limit, tail.meta.size.y <= limit,
              features.contains(tail.format.isBC7 ? .textureCompressionBC : .textureCompressionASTC),
              let native = blockGpuFormat(tail.format, srgb: tail.srgb) else { return nil }
        format = native
        block = tail.format
        srgb = tail.srgb
        levels = 0..<1
    }

    init?(_ input: ImageTextureInput, limit: UInt32, features: GpuRequiredFeatures,
          selectedLevel: Int? = nil, budgetHead: Bool = false) {
        let size = input.size
        let count = budgetHead
            ? ImageResidency.headMipCount(baseSize: size, mipCount: input.mipCount)
            : input.mipCount
        guard limit > 0, size.x > 0, size.y > 0, (1...32).contains(count) else { return nil }
        if let selectedLevel, !(0..<count).contains(selectedLevel) { return nil }
        srgb = input.blockInfo?.srgb ?? true
        if let info = input.blockInfo, info.format.isValid,
           features.contains(info.format.isBC7 ? .textureCompressionBC : .textureCompressionASTC),
           let target = blockGpuFormat(info.format, srgb: srgb) {
            let (bw, bh) = info.format.blockDimensions
            func physical(_ size: SIMD2<UInt32>) -> SIMD2<UInt32>? {
                let x = (UInt64(size.x) + UInt64(bw) - 1) / UInt64(bw) * UInt64(bw)
                let y = (UInt64(size.y) + UInt64(bh) - 1) / UInt64(bh) * UInt64(bh)
                guard x <= limit && y <= limit else { return nil }
                return SIMD2(UInt32(x), UInt32(y))
            }
            if let padded = physical(size),
               allMipBlockGridsMatch(size, padded, mipCount: UInt32(count), bw: bw, bh: bh) {
                block = info.format
                format = target
                levels = 0..<count
                return
            }
            // A page selected by the atlas can still bind its own exactly
            // sized compressed view, even when padding breaks smaller mips.
            if let selectedLevel, physical(input.dimensions(selectedLevel)) != nil {
                block = info.format
                format = target
                levels = selectedLevel..<(selectedLevel + 1)
                return
            }
        }
        guard let first = (0..<count).first(where: {
            let size = input.dimensions($0)
            guard size.x <= limit, size.y <= limit else { return false }
            // Allocation policy applies independently to each decoded level.
            // A caller may reject the dense base but still allow smaller mips.
            let maxBytes = min(input.blockInfo?.maxAlloc ?? UInt64.max, UInt64(Int.max))
            return UInt64(size.x) * UInt64(size.y) <= maxBytes / 4
        }), selectedLevel.map({ $0 >= first }) ?? true else { return nil }
        block = nil
        format = srgb ? .rgba8UnormSrgb : .rgba8Unorm
        levels = first..<count
    }

    func levelBytes(_ size: SIMD2<UInt32>) -> Int {
        if let block { return block.levelByteLen(width: size.x, height: size.y) ?? 0 }
        let (bytes, overflow) = (UInt64(size.x) * UInt64(size.y)).multipliedReportingOverflow(by: 4)
        return overflow ? 0 : Int(exactly: bytes) ?? 0
    }

    func logicalBytes(_ input: ImageTextureInput) -> UInt64 {
        levels.reduce(0) { $0 + UInt64(levelBytes(input.dimensions($1))) }
    }
}

/// Immutable backing for all views of one committed chain. Only a complete
/// chain is visible to the image cache, including when a worker is cancelled.
final class UploadedImageTexture: Sendable {
    let deviceKey: UInt64
    let sourceId: UInt64
    let generation: UInt64
    let plan: ImageTexturePlan
    let logicalBytes: UInt64
    let budgetHead: ManagedHeadTexture?
    let tailReaders: DeviceTailReaders?
    private let fixedViews: [any Sendable]
    var views: [any Sendable] { budgetHead?.views ?? fixedViews }
    var available: Bool { budgetHead?.isLive ?? true }

    init(deviceKey: UInt64, sourceId: UInt64, generation: UInt64,
         plan: ImageTexturePlan, logicalBytes: UInt64, views: [any Sendable], budgetHead: ManagedHeadTexture? = nil,
         tailReaders: DeviceTailReaders? = nil) {
        self.deviceKey = deviceKey
        self.sourceId = sourceId
        self.generation = generation
        self.plan = plan
        self.logicalBytes = logicalBytes
        self.fixedViews = budgetHead == nil ? views : []
        self.budgetHead = budgetHead
        self.tailReaders = tailReaders
    }

    func view<T>(_ level: Int, as type: T.Type = T.self) -> T? {
        guard plan.levels.contains(level) else { return nil }
        let index = level - plan.levels.lowerBound
        let views = self.views
        return views.indices.contains(index) ? views[index] as? T : nil
    }

    func matches(_ source: ImageTextureSource, key: UInt64, disabled: GpuRequiredFeatures) -> Bool {
        if let format = plan.block, disabled.contains(format.isBC7 ? .textureCompressionBC : .textureCompressionASTC) {
            return false
        }
        guard available else { return false }
        if let scope = source.budgetScope, ImageResidency.gpuBudgetActive() {
            guard budgetHead != nil else { return false }
            if source.gpuAllocID != 0 && !ImageResidency.isHeadResident(
                scope: scope, sourceID: source.sourceId, generation: source.generation, allocID: source.gpuAllocID
            ) { return false }
        }
        return sourceId == source.sourceId && generation == source.generation
            && deviceKey == key && plan.levels.contains(source.level)
            && plan.srgb != source.linear && (!plan.isBlockNative || source.blockMeta?.format == plan.block)
    }
}

/// Each backend provides a drawing-thread encoder and, where supported,
/// separate command streams for at most two concurrent workers.
protocol ImageTextureWriter: AnyObject, Sendable {
    var features: GpuRequiredFeatures { get }
    var workerCount: Int { get }
    func submitImageBatch(worker: Int, _ encode: () -> Void) -> Bool
    func encodeTail(_ tail: NativeImageTail, plan: ImageTexturePlan) -> (any Sendable)?
    func encodeDeviceTail(_ tile: DeviceTailTile, origin: SIMD2<UInt32>,
                          target: UploadedImageTexture?, worker: Int) -> (any Sendable)?
    func encode(_ input: ImageTextureInput, plan: ImageTexturePlan, worker: Int?,
                halfWritten: (@Sendable () -> Void)?, shouldContinue: () -> Bool) -> [any Sendable]?
}

extension ImageTextureWriter {
    /// CPU-writable textures need no additional command stream.
    func submitImageBatch(worker: Int, _ encode: () -> Void) -> Bool {
        encode()
        return true
    }

    func encodeDeviceTail(_ tile: DeviceTailTile, origin: SIMD2<UInt32>,
                          target: UploadedImageTexture?, worker: Int) -> (any Sendable)? { nil }

    func encodeTail(_ tail: NativeImageTail, plan: ImageTexturePlan) -> (any Sendable)? { nil }

    func upload(_ input: ImageTextureInput, deviceKey: UInt64, sourceId: UInt64, generation: UInt64,
                limit: UInt32, disabled: GpuRequiredFeatures = [], selectedLevel: Int? = nil,
                worker: Int? = nil, halfWritten: (@Sendable () -> Void)? = nil,
                budgetHead: Bool = false,
                shouldContinue: () -> Bool) -> UploadedImageTexture? {
        func build(_ plan: ImageTexturePlan) -> UploadedImageTexture? {
            guard shouldContinue(), let views = encode(input, plan: plan, worker: worker,
                    halfWritten: halfWritten, shouldContinue: shouldContinue),
                  views.count == plan.levels.count, shouldContinue() else { return nil }
            let managed: ManagedHeadTexture?
            if budgetHead {
                let slot: GpuResidentSlot?
                switch input {
                case .queued(let payload): slot = payload.slotWeak()
                case .decoded: slot = nil
                }
                managed = ManagedHeadTexture(views: views, slot: slot, deviceKey: deviceKey)
            } else { managed = nil }
            return UploadedImageTexture(deviceKey: deviceKey, sourceId: sourceId, generation: generation,
                                        plan: plan, logicalBytes: plan.logicalBytes(input), views: views, budgetHead: managed)
        }
        guard let plan = ImageTexturePlan(input, limit: limit, features: features.subtracting(disabled),
                                           selectedLevel: selectedLevel, budgetHead: budgetHead) else { return nil }
        if let result = build(plan) { return result }
        // A device can advertise support and still reject a particular
        // dimension. Never fall back to an unbounded CPU decode.
        guard plan.isBlockNative, shouldContinue(),
              let fallback = ImageTexturePlan(input, limit: limit, features: [], selectedLevel: selectedLevel, budgetHead: budgetHead)
        else { return nil }
        return build(fallback)
    }
}
