import Foundation
import RunePerf

#if DEBUG && !os(WASI)
/// Debug probe for decode-worker regressions. A placement test reads only
/// the calling thread's builds, independently of concurrently decoded images.
private enum SubMipBuilds {
    static let key = "Rune.Image.SubMipBuilds"

    static func record() {
        let local = Thread.current.threadDictionary
        let count = local[key] as? UInt64 ?? 0
        if count < UInt64.max { local[key] = count + 1 }
    }
}

@discardableResult
internal func takeSubMipBuildsOnCurrentThread() -> UInt64 {
    let local = Thread.current.threadDictionary
    let count = local[SubMipBuilds.key] as? UInt64 ?? 0
    local.removeObject(forKey: SubMipBuilds.key)
    return count
}
#endif

/// The atlas and stream slots are values. Split their leases on mutation so
/// one copy can release a buffer without erasing the other's contribution.
struct ImageStorageLease: Sendable {
    private var lease = MemoryLease.empty(gauge: ImageCache.memoryGauge)

    mutating func update(_ bytes: Int) {
        if !isKnownUniquelyReferenced(&lease) {
            lease = MemoryLease.empty(gauge: ImageCache.memoryGauge)
        }
        lease.set(Int64(bytes))
    }

    var bytes: Int { Int(clamping: lease.bytes) }
}

/// The full-resolution level is always ready. Alpha images also retain a first
/// reduction computed from the straight source, before premultiplication rounds it.
/// Bigger images finish off-thread so their first draw never builds a large tail.
internal final class ImageMipChain: @unchecked Sendable {
    private static let lazyPixelLimit = UInt64(STANDALONE_IMAGE_THRESHOLD) * UInt64(STANDALONE_IMAGE_THRESHOLD)
    private let lock = NSLock()
    private let lease = MemoryLease.empty(gauge: ImageCache.memoryGauge)
    private let prefix: [ImageMipLevel]
    private var pending: MipStepper?
    private var complete: [ImageMipLevel]?
    let count: Int
    let opaque: Bool

    init(eager levels: [ImageMipLevel], verifiedOpaque: Bool? = nil) {
        // A public mip chain may contain caller-supplied levels. A single
        // alpha of 254 in any level rules out hardware filtering.
        opaque = verifiedOpaque ?? (!levels.isEmpty && levels.allSatisfy { level in
            guard level.width > 0, level.height > 0,
                  pixelsRGBAByteLen(level.width, level.height) == level.rgba.count else { return false }
            return level.rgba.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for i in stride(from: 3, to: bytes.count, by: 4) where bytes[i] != 255 { return false }
                return true
            }
        })
        prefix = levels
        count = levels.count
        record(levels)
    }

    init(width: UInt32, height: UInt32, straight: Data, generateMips: Bool = true) {
        guard let stepper = MipStepper(width: width, height: height, straightRGBA: straight) else {
            prefix = []
            count = 0
            opaque = false
            return
        }
        // MipStepper already checks every source alpha. Reducing a
        // constant 255 alpha preserves it, including lazily generated mips.
        opaque = !stepper.hasTransparency
        let depth = generateMips ? LinearMipGenerator.mipCount(width: width, height: height) : 1
        count = depth
        if depth > 1 {
            if UInt64(width) * UInt64(height) > Self.lazyPixelLimit {
                #if DEBUG && !os(WASI)
                if depth > 2 { SubMipBuilds.record() }
                #endif
                stepper.step(budgetPixels: Int.max)
            } else if stepper.hasTransparency {
                stepper.step(budgetPixels: Int(max(1, width / 2)) * Int(max(1, height / 2)))
            }
        }
        prefix = stepper.mips
        if prefix.count < depth { pending = stepper }
        record(prefix)
    }

    var first: ImageMipLevel? { prefix.first }
    var materializedBytes: Int { Int(clamping: lease.bytes) }

    private func record(_ levels: [ImageMipLevel]) {
        lease.set(levels.reduce(0) { $0 + Int64($1.rgba.count) })
    }

    var levels: [ImageMipLevel] {
        if prefix.count == count { return prefix }
        return lock.withLock {
            if let complete { return complete }
            guard let pending else { return prefix }
            #if DEBUG && !os(WASI)
            SubMipBuilds.record()
            #endif
            pending.step(budgetPixels: Int.max)
            let result = pending.mips
            complete = result
            record(result)
            self.pending = nil
            return result
        }
    }

    func level(_ index: Int) -> ImageMipLevel? {
        guard index >= 0 && index < count else { return nil }
        if index < prefix.count { return prefix[index] }
        let all = levels
        return all.indices.contains(index) ? all[index] : nil
    }

    func level(for drawn: SIMD2<Float>, filter: ImageFilter = .linear, limit: UInt32 = .max) -> Int? {
        guard let base = prefix.first, base.width > 0, base.height > 0 else { return nil }
        return Self.level(size: SIMD2(base.width, base.height), count: count, drawn: drawn, filter: filter, limit: limit)
    }

    static func level(size: SIMD2<UInt32>, count: Int, drawn: SIMD2<Float>, filter: ImageFilter, limit: UInt32) -> Int {
        let targetWidth = drawn.x.isNaN ? 1 : min(Float(size.x), max(1, drawn.x))
        let targetHeight = drawn.y.isNaN ? 1 : min(Float(size.y), max(1, drawn.y))
        var width = size.x
        var height = size.y
        var index = 0
        while index + 1 < count {
            let w = max(1, width / 2), h = max(1, height / 2)
            if max(width, height) <= limit
                && (filter != .linear || Float(w) < targetWidth || Float(h) < targetHeight) {
                break
            }
            index += 1
            width = w
            height = h
        }
        return index
    }
}

extension LinearMipGenerator {
    public static func mipCount(width: UInt32, height: UInt32) -> Int {
        guard width > 0, height > 0 else { return 0 }
        return UInt32.bitWidth - max(width, height).leadingZeroBitCount
    }
}

extension DecodedImage {
    /// Number of levels through the final 1×1 image, without building the smaller levels.
    public var mipCount: Int { blocks?.levels.count ?? primaryMips.count }

    /// Select the smallest mip which still covers the requested physical pixel size.
    public func mipLevel(for drawn: SIMD2<Float>) -> Int? {
        blocks?.info.level(for: drawn, filter: .linear, limit: .max) ?? primaryMips.level(for: drawn)
    }

    /// Borrow sRGB-encoded, linear-premultiplied pixels in the image's native gamut.
    public func withMip<R>(_ level: Int, _ body: (UInt32, UInt32, Data) throws -> R) rethrows -> R? {
        guard let mip = primaryMips.level(level) else { return nil }
        return try body(mip.width, mip.height, mip.rgba)
    }

    /// Export a level in straight-alpha sRGB.
    public func mipToRGBA(_ level: Int) -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        if let blocks { return blocks.decodeStraight(level, gamut: gamut, convertToSRGB: true) }
        return withMip(level) { ($0, $1, gamut.straightSRGB(Array($2), premultiplied: true)) }
    }
}

extension CachedImage {
    public var mipCount: Int { state.decoded?.mipCount ?? 0 }

    public func mipLevel(for drawn: SIMD2<Float>) -> Int? {
        state.decoded?.mipLevel(for: drawn)
    }

    public func withMip<R>(_ level: Int, _ body: (UInt32, UInt32, Data) throws -> R) rethrows -> R? {
        try state.decoded?.withMip(level, body)
    }

    public func mipToRGBA(_ level: Int) -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        state.decoded?.mipToRGBA(level)
    }
}
