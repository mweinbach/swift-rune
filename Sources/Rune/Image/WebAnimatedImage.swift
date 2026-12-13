import Foundation

/// Decoded pixel byte cap for an eager animation's mip chains (`crates/rune-image/src/animated/mod.rs::BUDGET`).
public let EAGER_ANIMATION_BUDGET: UInt64 = 256 << 20

/// Decision for a single frame decoded by WebCodecs `ImageDecoder`
/// (`crates/rune-image/src/animated/web.rs::BrowserFrameStep`, upstream `25ba6d944`).
public enum BrowserFrameStep: Sendable, Equatable {
    /// Frame fits limits and budget; build its mips and continue.
    case `continue`
    /// Stop decoding further frames and keep frames accepted so far (e.g. dimension mismatch).
    case stop
    /// Animation exceeds the eager memory budget; keep frame 0 still and stop.
    case fallBackToStill
}

/// Platform-independent WebCodecs `ImageDecoder` format sniffing, repetition count conversion,
/// and eager animation budget helpers (`crates/rune-image/src/animated/{mod,web}.rs`, upstream `25ba6d944`).
public enum WebAnimatedImage: Sendable {
    /// Explicitly scaled image-cache requests default to a single frame. A
    /// streaming threshold opts into browser animation up to its eager budget.
    public static func allowBrowserAnimation(maxRasterPx: UInt32?, limits: ImageLimits) -> Bool {
        !limits.firstFrameOnly && (maxRasterPx == nil || limits.streamAnimationsOver != nil)
    }

    /// Approximate CPU bytes retained by one animation frame's mip chain (`w * h * 4 * 4/3`).
    public static func eagerFrameBytes(width: UInt32, height: UInt32) -> UInt64 {
        let (bytes, overflow) = (UInt64(width) * UInt64(height)).multipliedReportingOverflow(by: 16)
        return overflow ? .max : max(1, bytes / 3)
    }

    /// Maximum total bytes an eager animation may retain under `limits`.
    public static func eagerAnimationBudget(limits: ImageLimits) -> UInt64 {
        let cap = min(EAGER_ANIMATION_BUDGET, limits.effectiveMaxAlloc)
        if let threshold = limits.streamAnimationsOver {
            return min(threshold, cap)
        }
        return cap
    }

    /// Whether `frameCount` frames of `perFrame` bytes fit within `eagerBudget`.
    public static func fitsEagerBudget(frameCount: Int, perFrame: UInt64, eagerBudget: UInt64) -> Bool {
        guard frameCount >= 0 else { return false }
        let (total, overflow) = UInt64(frameCount).multipliedReportingOverflow(by: perFrame)
        return (overflow ? UInt64.max : total) <= eagerBudget
    }

    /// Returns the canonical MIME type for a browser-decoded format that can animate (GIF,
    /// animated WebP, or APNG), or `nil` for still formats (`animated/web.rs::animated_mime`).
    public static func animatedMime(_ bytes: Data) -> String? {
        let b = Array(bytes)
        if b.count >= 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38
            && (b[4] == 0x37 || b[4] == 0x39) && b[5] == 0x61 {
            return "image/gif"
        }
        if isAnimatedWebP(b) {
            return "image/webp"
        }
        if isAPNG(b) {
            return "image/png"
        }
        return nil
    }

    /// RFC 9649 §2.7: an animated WebP starts with `RIFF....WEBP` followed by a `VP8X` chunk whose
    /// flags byte (offset 20) sets the Animation bit (`0x02`).
    private static func isAnimatedWebP(_ b: [UInt8]) -> Bool {
        b.count >= 21
            && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
            && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50
            && b[12] == 0x56 && b[13] == 0x50 && b[14] == 0x38 && b[15] == 0x58
            && (b[20] & 0x02) != 0
    }

    /// APNG specification: an `acTL` chunk of length 8 appears before the first `IDAT`/`IEND`
    /// with `num_frames > 1`.
    private static func isAPNG(_ b: [UInt8]) -> Bool {
        guard b.count >= 8,
              b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47,
              b[4] == 0x0D, b[5] == 0x0A, b[6] == 0x1A, b[7] == 0x0A else {
            return false
        }
        var pos = 8
        while pos + 12 <= b.count {
            let len = (UInt64(b[pos]) << 24)
                | (UInt64(b[pos + 1]) << 16)
                | (UInt64(b[pos + 2]) << 8)
                | UInt64(b[pos + 3])
            let k0 = b[pos + 4], k1 = b[pos + 5], k2 = b[pos + 6], k3 = b[pos + 7]
            let (dataEnd, ov1) = UInt64(pos + 8).addingReportingOverflow(len)
            if ov1 { break }
            let (nextU64, ov2) = dataEnd.addingReportingOverflow(4)
            if ov2 || nextU64 > UInt64(b.count) { break }
            if k0 == 0x61 && k1 == 0x63 && k2 == 0x54 && k3 == 0x4C && len == 8 { // "acTL"
                let numFrames = (UInt32(b[pos + 8]) << 24)
                    | (UInt32(b[pos + 9]) << 16)
                    | (UInt32(b[pos + 10]) << 8)
                    | UInt32(b[pos + 11])
                return numFrames > 1
            }
            if (k0 == 0x49 && k1 == 0x44 && k2 == 0x41 && k3 == 0x54) // "IDAT"
                || (k0 == 0x49 && k1 == 0x45 && k2 == 0x4E && k3 == 0x44) { // "IEND"
                break
            }
            pos = Int(nextU64)
        }
        return false
    }

    /// Converts WebCodecs `ImageTrack.repetitionCount` into Rune's play count (`nil` loops forever).
    ///
    /// Per W3C WebCodecs, `Infinity` repeats forever, `0` plays once (0 repeats), and finite `n`
    /// repeats `n` times (`n + 1` plays total). Non-finite or negative values loop forever
    /// (`animated/web.rs::plays_from_repetition_count`).
    public static func playsFromRepetitionCount(_ repetitionCount: Double) -> UInt32? {
        guard repetitionCount.isFinite && repetitionCount >= 0.0 else {
            return nil
        }
        let repeats = repetitionCount.rounded(.towardZero)
        if repeats >= Double(UInt32.max) {
            return UInt32.max
        }
        let r = UInt32(repeats)
        return r == UInt32.max ? UInt32.max : r + 1
    }
}

/// Accumulates WebCodecs `ImageDecoder` frames using the same dimension, memory-budget, timing,
/// and loop-count rules as native eager animation decoding
/// (`crates/rune-image/src/animated/web.rs::BrowserAnimationBuilder`, upstream `25ba6d944`).
public struct BrowserAnimationBuilder: Sendable {
    public let frameCount: Int
    public let plays: UInt32?
    public let limits: ImageLimits
    public let maxRasterPx: UInt32?

    private var firstSrcSize: (UInt32, UInt32)? = nil
    private var perFrame: UInt64 = 1
    private let eagerBudget: UInt64
    private var firstMips: [ImageMipLevel]? = nil
    private var restMips: [[ImageMipLevel]] = []
    private var durations: [Double] = []
    private var ends: [Double] = []
    private var elapsed: Double = 0.0
    private var fellBackToStill: Bool = false

    public init(
        frameCount: Int,
        repetitionCount: Double,
        limits: ImageLimits,
        maxRasterPx: UInt32? = nil
    ) {
        self.frameCount = max(0, frameCount)
        self.plays = WebAnimatedImage.playsFromRepetitionCount(repetitionCount)
        self.limits = limits
        self.maxRasterPx = maxRasterPx
        self.eagerBudget = WebAnimatedImage.eagerAnimationBudget(limits: limits)
        self.restMips.reserveCapacity(min(max(0, self.frameCount - 1), 256))
        self.durations.reserveCapacity(min(max(0, frameCount), 256))
        self.ends.reserveCapacity(min(max(0, frameCount), 256))
    }

    /// Validates a decoded frame's source dimensions before downsampling or mip generation
    /// (`BrowserAnimationBuilder::check_frame`).
    public mutating func checkFrame(srcWidth: UInt32, srcHeight: UInt32) throws -> BrowserFrameStep {
        guard let (fw, fh) = firstSrcSize else {
            let (outW, outH) = try BrowserRasterPlan.animationSize(
                width: srcWidth, height: srcHeight, maxRasterPx: maxRasterPx, limits: limits
            )
            firstSrcSize = (srcWidth, srcHeight)
            perFrame = WebAnimatedImage.eagerFrameBytes(width: outW, height: outH)
            return .continue
        }
        if srcWidth != fw || srcHeight != fh {
            return .stop
        }
        let nextCount = 1 + restMips.count + 1
        if !WebAnimatedImage.fitsEagerBudget(frameCount: nextCount, perFrame: perFrame, eagerBudget: eagerBudget) {
            fellBackToStill = true
            return .fallBackToStill
        }
        return .continue
    }

    /// Records a frame's mip chain and WebCodecs microsecond duration (`BrowserAnimationBuilder::push_frame`).
    /// After frame 0, returns `.fallBackToStill` immediately if the declared frame count exceeds
    /// the eager memory budget so remaining frames are not decoded unnecessarily.
    public mutating func pushFrame(durationUs: Double, mips: [ImageMipLevel]) -> BrowserFrameStep {
        let ms = (durationUs.isFinite && durationUs > 0.0) ? (durationUs / 1000.0) : 0.0
        let sec = AnimationScanner.frameDurationSeconds(ms: ms)
        elapsed += sec
        durations.append(sec)
        ends.append(elapsed)
        if firstMips == nil {
            firstMips = mips
            if limits.firstFrameOnly || !WebAnimatedImage.fitsEagerBudget(
                frameCount: frameCount, perFrame: perFrame, eagerBudget: eagerBudget
            ) {
                fellBackToStill = true
                return .fallBackToStill
            }
        } else {
            restMips.append(mips)
        }
        return .continue
    }

    /// Consumes the builder into a `DecodedImage` (animated when at least two frames were accepted
    /// within budget, or frame 0 still otherwise) (`BrowserAnimationBuilder::finish`).
    public func finish(id: String = "web-animated") -> DecodedImage? {
        guard let first = firstMips, let mip0 = first.first else { return nil }
        if fellBackToStill || restMips.isEmpty {
            return DecodedImage(
                id: id,
                width: mip0.width,
                height: mip0.height,
                frames: [],
                loopCount: 0,
                prepared: [ImageMipChain(eager: first, verifiedOpaque: false)],
                animationSource: true
            )
        }
        var animFrames: [AnimatedImageFrame] = []
        animFrames.reserveCapacity(1 + restMips.count)
        let firstStraight = Data(LinearMipGenerator.straightRGBA(Array(mip0.rgba)))
        animFrames.append(AnimatedImageFrame(
            width: mip0.width,
            height: mip0.height,
            rgba: firstStraight,
            durationSeconds: durations.first ?? 0.1
        ))
        for (idx, chain) in restMips.enumerated() {
            guard let m0 = chain.first else { continue }
            let straight = Data(LinearMipGenerator.straightRGBA(Array(m0.rgba)))
            let dur = (idx + 1 < durations.count) ? durations[idx + 1] : 0.1
            animFrames.append(AnimatedImageFrame(
                width: m0.width,
                height: m0.height,
                rgba: straight,
                durationSeconds: dur
            ))
        }
        let loopCount = plays.map { Int(clamping: $0) } ?? 0
        return DecodedImage(
            id: id,
            width: mip0.width,
            height: mip0.height,
            frames: animFrames,
            loopCount: loopCount,
            prepared: ([first] + restMips).map { ImageMipChain(eager: $0, verifiedOpaque: false) }, generateMips: limits.mips
        )
    }
}

/// Shared preflight for local encoded data and bytes returned by fetch. The
/// browser may shrink a still during decode. Animated sources also need room
/// for the full source canvas before compositing and resizing.
struct BrowserRasterPlan {
    let resize: SIMD2<UInt32>?
    let animate: Bool

    init(_ bytes: [UInt8], maxRasterPx: UInt32?, limits: ImageLimits, preserveAnimation: Bool = false) throws {
        let preflight = maxRasterPx == nil ? limits : limits.forWebScaledPreflight
        let (width, height) = try ImageHeaderValidator.probeDimensions(bytes, limits: preflight)
        resize = try maxRasterPx.flatMap { try RasterProbe(bytes).webResizeTarget(maxPx: $0, limits: limits) }
        let enabled = preserveAnimation ? !limits.firstFrameOnly
            : WebAnimatedImage.allowBrowserAnimation(maxRasterPx: maxRasterPx, limits: limits)
        animate = enabled && (maxRasterPx == nil || limits.sourceFitsAlloc(width: width, height: height))
    }

    static func animationSize(
        width: UInt32, height: UInt32, maxRasterPx: UInt32?, limits: ImageLimits
    ) throws -> (UInt32, UInt32) {
        var out = (width, height)
        if let maxRasterPx {
            guard limits.sourceFitsAlloc(width: width, height: height) else {
                throw ImageLoadError("exceeds pixel budget")
            }
            out = LinearMipGenerator.scaledDimensions(width: width, height: height, maxPx: maxRasterPx)
        }
        guard limits.fits(width: out.0, height: out.1) else { throw ImageLoadError("exceeds pixel budget") }
        return out
    }
}

/// Generate at most a slice of a single frame before returning control to the
/// browser. A complete result owns the already-generated chains and original
/// straight frames, so presentation never regenerates them on the UI turn.
final class BrowserMipWork {
    private let name: String
    private let frames: [AnimatedImageFrame]
    private let plays: Int
    private let intrinsicSize: (Float, Float)?
    private var chains: [ImageMipChain] = []
    private var current: MipStepper?
    private let generateMips: Bool

    init(name: String, frames: [AnimatedImageFrame], plays: Int = 0, intrinsicSize: (Float, Float)? = nil,
         generateMips: Bool = true) {
        self.generateMips = generateMips
        self.name = name
        self.frames = frames
        self.plays = plays
        self.intrinsicSize = intrinsicSize
    }

    convenience init(width: UInt32, height: UInt32, bytes: Data) {
        self.init(name: "rgba", frames: [AnimatedImageFrame(width: width, height: height, rgba: bytes, durationSeconds: 0)])
    }

    func step(budgetPixels: Int = 1 << 15) throws -> DecodedImage? {
        guard let first = frames.first else { throw ImageLoadError("image contains no frames") }
        if chains.count < frames.count {
            let frame = frames[chains.count]
            if current == nil {
                current = MipStepper(width: frame.width, height: frame.height, straightRGBA: frame.rgba)
            }
            guard let current else { throw ImageLoadError("invalid browser image frame") }
            guard !generateMips || current.step(budgetPixels: max(1, budgetPixels)) else { return nil }
            chains.append(ImageMipChain(eager: current.mips, verifiedOpaque: !current.hasTransparency))
            self.current = nil
        }
        guard chains.count == frames.count else { return nil }
        return DecodedImage(id: name, width: first.width, height: first.height, frames: frames,
                            loopCount: plays, intrinsicSize: intrinsicSize, prepared: chains, generateMips: generateMips)
    }
}

#if os(WASI)
// The reactor invokes slices serially on its single-threaded event loop.
extension BrowserMipWork: @unchecked Sendable {
    func schedule(alive: @escaping @Sendable () -> Bool,
                  finish: @escaping @Sendable (Result<DecodedImage, ImageLoadError>) -> Void) {
        guard alive() else { return }
        do {
            if let image = try step() {
                if alive() { finish(.success(image)) }
            } else {
                WASIEventLoop.schedule { [self] in schedule(alive: alive, finish: finish) }
            }
        } catch {
            finish(.failure(ImageLoadError("\(name): \(error)")))
        }
    }
}
#endif
