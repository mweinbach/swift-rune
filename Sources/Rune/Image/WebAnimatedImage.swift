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
    /// Approximate CPU bytes retained by one animation frame's mip chain (`w * h * 4 * 4/3`).
    public static func eagerFrameBytes(width: UInt32, height: UInt32) -> UInt64 {
        max(1, UInt64(width) * UInt64(height) * 16 / 3)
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
        return !overflow && total <= eagerBudget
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
        self.restMips.reserveCapacity(min(max(0, frameCount - 1), 256))
        self.durations.reserveCapacity(min(max(0, frameCount), 256))
        self.ends.reserveCapacity(min(max(0, frameCount), 256))
    }

    /// Validates a decoded frame's source dimensions before downsampling or mip generation
    /// (`BrowserAnimationBuilder::check_frame`).
    public mutating func checkFrame(srcWidth: UInt32, srcHeight: UInt32) throws -> BrowserFrameStep {
        guard let (fw, fh) = firstSrcSize else {
            guard limits.fits(width: srcWidth, height: srcHeight, bytesPerPixel: 4) else {
                throw ImageLoadError("exceeds pixel budget")
            }
            let (outW, outH) = maxRasterPx.map {
                LinearMipGenerator.scaledDimensions(width: srcWidth, height: srcHeight, maxPx: $0)
            } ?? (srcWidth, srcHeight)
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
            if !WebAnimatedImage.fitsEagerBudget(frameCount: frameCount, perFrame: perFrame, eagerBudget: eagerBudget) {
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
                mips: first,
                frames: [],
                loopCount: 0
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
            mips: first,
            frames: animFrames,
            loopCount: loopCount
        )
    }
}
