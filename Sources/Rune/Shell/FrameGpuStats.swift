/// Counters use saturating arithmetic so a producer never appears to reset on overflow.
private extension UInt64 {
    func gpuAdding(_ rhs: UInt64) -> UInt64 {
        let (value, overflow) = addingReportingOverflow(rhs)
        return overflow ? .max : value
    }
}

/// Cumulative reasons a renderer redrew the full surface.
public struct DamageWholeReasons: Sendable, Hashable, Codable {
    public var mostChanged: UInt64
    public var manyChanged: UInt64
    public var reordered: UInt64
    public var layerOrEffect: UInt64
    public var surfaceForcesWhole: UInt64
    public var keptBehindOrInit: UInt64
    public var glyphAtlas: UInt64
    public var image: UInt64
    public var retainedPose: UInt64
    public var other: UInt64

    public init(
        mostChanged: UInt64 = 0, manyChanged: UInt64 = 0, reordered: UInt64 = 0, layerOrEffect: UInt64 = 0,
        surfaceForcesWhole: UInt64 = 0, keptBehindOrInit: UInt64 = 0, glyphAtlas: UInt64 = 0,
        image: UInt64 = 0, retainedPose: UInt64 = 0, other: UInt64 = 0
    ) {
        self.mostChanged = mostChanged
        self.manyChanged = manyChanged
        self.reordered = reordered
        self.layerOrEffect = layerOrEffect
        self.surfaceForcesWhole = surfaceForcesWhole
        self.keptBehindOrInit = keptBehindOrInit
        self.glyphAtlas = glyphAtlas
        self.image = image
        self.retainedPose = retainedPose
        self.other = other
    }

    /// Older monitor traces grouped layer and effect fallbacks under reordered.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mostChanged = try c.decode(UInt64.self, forKey: .mostChanged)
        manyChanged = try c.decode(UInt64.self, forKey: .manyChanged)
        reordered = try c.decode(UInt64.self, forKey: .reordered)
        layerOrEffect = try c.decodeIfPresent(UInt64.self, forKey: .layerOrEffect) ?? 0
        surfaceForcesWhole = try c.decode(UInt64.self, forKey: .surfaceForcesWhole)
        keptBehindOrInit = try c.decode(UInt64.self, forKey: .keptBehindOrInit)
        glyphAtlas = try c.decode(UInt64.self, forKey: .glyphAtlas)
        image = try c.decode(UInt64.self, forKey: .image)
        retainedPose = try c.decode(UInt64.self, forKey: .retainedPose)
        other = try c.decode(UInt64.self, forKey: .other)
    }

    public mutating func recordReason(_ reason: String) {
        switch reason {
        case "most of it changed", "apple tbdr area", "mobile tbdr area", "low fill rate uma area":
            mostChanged = mostChanged.gpuAdding(1)
        case "many changed": manyChanged = manyChanged.gpuAdding(1)
        case "reordered": reordered = reordered.gpuAdding(1)
        case "layer", "backdrop blur", "effect", "surface":
            layerOrEffect = layerOrEffect.gpuAdding(1)
        case "surface forces whole", "legacy intel dx12", "dx12 warp", "whole frames",
             "not in place", "alpha", "compositor", "translucent clear", "drag resize sync",
             "apple tbdr size", "mobile tbdr size", "damage gate":
            surfaceForcesWhole = surfaceForcesWhole.gpuAdding(1)
        case "new size, colour or swap chain", "scroll", "scroll blit",
             "kept behind", "no previous frame", "a new swap chain", "first", "size",
             "clear", "no copy or blit", "empty":
            keptBehindOrInit = keptBehindOrInit.gpuAdding(1)
        case "glyph atlas", "glyph atlas reset", "glyph atlas fill", "fade stops":
            glyphAtlas = glyphAtlas.gpuAdding(1)
        case "image": image = image.gpuAdding(1)
        case "retained pose", "retained pose arm": retainedPose = retainedPose.gpuAdding(1)
        default: other = other.gpuAdding(1)
        }
    }

    public var total: UInt64 {
        mostChanged.gpuAdding(manyChanged).gpuAdding(reordered).gpuAdding(layerOrEffect)
            .gpuAdding(surfaceForcesWhole).gpuAdding(keptBehindOrInit).gpuAdding(glyphAtlas)
            .gpuAdding(image).gpuAdding(retainedPose).gpuAdding(other)
    }

    public func isMonotonic(from previous: Self) -> Bool {
        mostChanged >= previous.mostChanged && manyChanged >= previous.manyChanged
            && reordered >= previous.reordered && layerOrEffect >= previous.layerOrEffect
            && surfaceForcesWhole >= previous.surfaceForcesWhole
            && keptBehindOrInit >= previous.keptBehindOrInit && glyphAtlas >= previous.glyphAtlas
            && image >= previous.image && retainedPose >= previous.retainedPose && other >= previous.other
    }

    public func checkedDelta(since baseline: Self) -> Self? {
        guard isMonotonic(from: baseline) else { return nil }
        return Self(
            mostChanged: mostChanged - baseline.mostChanged,
            manyChanged: manyChanged - baseline.manyChanged,
            reordered: reordered - baseline.reordered,
            layerOrEffect: layerOrEffect - baseline.layerOrEffect,
            surfaceForcesWhole: surfaceForcesWhole - baseline.surfaceForcesWhole,
            keptBehindOrInit: keptBehindOrInit - baseline.keptBehindOrInit,
            glyphAtlas: glyphAtlas - baseline.glyphAtlas,
            image: image - baseline.image,
            retainedPose: retainedPose - baseline.retainedPose,
            other: other - baseline.other
        )
    }
}

/// Cumulative work issued by a single renderer. A change of producer starts a new interval.
public struct DamageFastPathSnapshot: Sendable, Hashable, Codable {
    public private(set) var producerId: UInt64
    public var partialFrames: UInt64
    public var wholeFrames: UInt64
    public var damagePctSum: UInt64
    public var wholeReasons: DamageWholeReasons

    public init(
        producerId: UInt64 = 0, partialFrames: UInt64 = 0, wholeFrames: UInt64 = 0,
        damagePctSum: UInt64 = 0, wholeReasons: DamageWholeReasons = .init()
    ) {
        self.producerId = producerId
        self.partialFrames = partialFrames
        self.wholeFrames = wholeFrames
        self.damagePctSum = damagePctSum
        self.wholeReasons = wholeReasons
    }

    public func withProducer(_ producerId: UInt64) -> Self {
        var copy = self
        copy.producerId = producerId
        return copy
    }

    public var totalFrames: UInt64 { partialFrames.gpuAdding(wholeFrames) }

    public mutating func recordFrame(damagePct: UInt8, wholeWhy: String?) {
        damagePctSum = damagePctSum.gpuAdding(UInt64(min(damagePct, 100)))
        if let reason = wholeWhy {
            wholeFrames = wholeFrames.gpuAdding(1)
            wholeReasons.recordReason(reason)
        } else {
            partialFrames = partialFrames.gpuAdding(1)
        }
    }

    public func isMonotonic(from previous: Self) -> Bool {
        producerId == previous.producerId && partialFrames >= previous.partialFrames
            && wholeFrames >= previous.wholeFrames && damagePctSum >= previous.damagePctSum
            && wholeReasons.isMonotonic(from: previous.wholeReasons)
    }

    public func checkedDelta(since baseline: Self) -> Self? {
        guard producerId == baseline.producerId, partialFrames >= baseline.partialFrames,
              wholeFrames >= baseline.wholeFrames, damagePctSum >= baseline.damagePctSum,
              let reasons = wholeReasons.checkedDelta(since: baseline.wholeReasons) else { return nil }
        return Self(
            partialFrames: partialFrames - baseline.partialFrames,
            wholeFrames: wholeFrames - baseline.wholeFrames,
            damagePctSum: damagePctSum - baseline.damagePctSum,
            wholeReasons: reasons
        )
    }
}

/// Work associated with one submitted frame, including the damaged fraction.
/// GPU timings may arrive later as a CompletedGpuTime for the same sequence.
public struct FrameGpuStats: Sendable, Hashable, Codable {
    public var gpuUs: UInt32?
    public var drawCalls: UInt16
    public var renderPasses: UInt8
    public var damagePct: UInt8
    public var wholeWhy: String?

    public init(
        gpuUs: UInt32? = nil, drawCalls: UInt16 = 0, renderPasses: UInt8 = 0,
        damagePct: UInt8 = 0, wholeWhy: String? = nil
    ) {
        self.gpuUs = gpuUs
        self.drawCalls = drawCalls
        self.renderPasses = renderPasses
        self.damagePct = min(damagePct, 100)
        self.wholeWhy = wholeWhy
    }
}

public struct CompletedGpuTime: Sendable, Hashable, Codable {
    public var seq: UInt64
    public var gpuUs: UInt32

    public init(seq: UInt64, gpuUs: UInt32) {
        self.seq = seq
        self.gpuUs = gpuUs
    }
}

public struct GpuMeta: Sendable, Hashable, Codable {
    public var adapterName: String
    public var vendorId: UInt32
    public var deviceId: UInt32
    public var backend: String
    public var driver: String
    public var driverInfo: String
    public var surfaceFormat: String
    public var presentMode: String
    public var frameLatency: UInt32
    public var forcesWholeFrames: Bool

    public init(
        adapterName: String = "", vendorId: UInt32 = 0, deviceId: UInt32 = 0, backend: String = "",
        driver: String = "", driverInfo: String = "", surfaceFormat: String = "",
        presentMode: String = "", frameLatency: UInt32 = 0, forcesWholeFrames: Bool = false
    ) {
        self.adapterName = adapterName
        self.vendorId = vendorId
        self.deviceId = deviceId
        self.backend = backend
        self.driver = driver
        self.driverInfo = driverInfo
        self.surfaceFormat = surfaceFormat
        self.presentMode = presentMode
        self.frameLatency = frameLatency
        self.forcesWholeFrames = forcesWholeFrames
    }
}

/// A rounded estimate of work from physical left/top/right/bottom damage rectangles.
/// The damage planner normally supplies disjoint rectangles. Overlap saturates at 100%.
public func damageAreaPct(_ rects: [SIMD4<Int32>], size: (UInt32, UInt32)) -> UInt8 {
    let total = UInt64(size.0) * UInt64(size.1)
    guard total != 0, !rects.isEmpty else { return 0 }
    let maxX = Int32(clamping: size.0), maxY = Int32(clamping: size.1)
    var area: UInt64 = 0
    for rect in rects {
        let left = min(maxX, max(0, rect.x)), top = min(maxY, max(0, rect.y))
        let right = min(maxX, max(left, rect.z)), bottom = min(maxY, max(top, rect.w))
        area = area.gpuAdding(UInt64(right - left) * UInt64(bottom - top))
    }
    guard area > 0 else { return 0 }
    // The surface can occupy nearly 2^64 pixels. Keep all the product bits
    // and round once, with a non-zero floor for a small but visible patch.
    let scaled = min(area, total).multipliedFullWidth(by: 100)
    let (low, carry) = scaled.low.addingReportingOverflow(total / 2)
    let result = total.dividingFullWidth((scaled.high + (carry ? 1 : 0), low))
    return UInt8(max(1, result.quotient))
}
