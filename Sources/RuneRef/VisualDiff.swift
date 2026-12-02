import Foundation

// MARK: - Live Visual Diff, OKLab ΔE Heatmap & Click-to-Blame (`RuneRef`)

/// Interactive comparison modes supported by the live visual diff workbench.
public enum VisualDiffMode: String, Sendable, Equatable, Codable, CaseIterable {
    case sideBySide = "Side-by-Side"
    case swipe = "Swipe"
    case onionSkin = "Onion-Skin"
    case magentaDiff = "Magenta Diff"
    case oklabHeatmap = "OKLab ΔE"
}

/// Pixel-level & perceptual OKLab ΔE differential report between two `Frame`s.
public struct VisualDiffReport: Sendable, Equatable, Codable {
    public var expectedWidth: Int
    public var expectedHeight: Int
    public var actualWidth: Int
    public var actualHeight: Int
    public var dimensionsMatch: Bool
    public var totalPixels: Int
    public var differingPixels: Int
    public var diffPct: Double
    public var maxChannelDelta: Int
    public var psnr: Double
    public var maxDeltaE: Float
    public var meanDeltaE: Float
    public var worstX: Int?
    public var worstY: Int?
    public var worstExpectedRGBA: [UInt8]?
    public var worstActualRGBA: [UInt8]?
    public var tolerance: Int
    public var maxDiffPct: Double
    public var passed: Bool

    public init(
        expectedWidth: Int,
        expectedHeight: Int,
        actualWidth: Int,
        actualHeight: Int,
        dimensionsMatch: Bool,
        totalPixels: Int,
        differingPixels: Int,
        diffPct: Double,
        maxChannelDelta: Int,
        psnr: Double,
        maxDeltaE: Float,
        meanDeltaE: Float,
        worstX: Int?,
        worstY: Int?,
        worstExpectedRGBA: [UInt8]?,
        worstActualRGBA: [UInt8]?,
        tolerance: Int,
        maxDiffPct: Double,
        passed: Bool
    ) {
        self.expectedWidth = expectedWidth
        self.expectedHeight = expectedHeight
        self.actualWidth = actualWidth
        self.actualHeight = actualHeight
        self.dimensionsMatch = dimensionsMatch
        self.totalPixels = totalPixels
        self.differingPixels = differingPixels
        self.diffPct = diffPct
        self.maxChannelDelta = maxChannelDelta
        self.psnr = psnr
        self.maxDeltaE = maxDeltaE
        self.meanDeltaE = meanDeltaE
        self.worstX = worstX
        self.worstY = worstY
        self.worstExpectedRGBA = worstExpectedRGBA
        self.worstActualRGBA = worstActualRGBA
        self.tolerance = tolerance
        self.maxDiffPct = maxDiffPct
        self.passed = passed
    }
}

/// Complete output of `VisualDiff.compare`, including summary metrics and rendered diff/heatmap `Frame`s.
public struct VisualDiffResult: Sendable, Equatable {
    public var report: VisualDiffReport
    public var magentaFrame: Frame
    public var heatmapFrame: Frame

    public init(report: VisualDiffReport, magentaFrame: Frame, heatmapFrame: Frame) {
        self.report = report
        self.magentaFrame = magentaFrame
        self.heatmapFrame = heatmapFrame
    }
}

/// Reusable in-memory visual diff engine with perceptual OKLab ΔE heatmaps, interactive composites,
/// and per-pixel primitive blame.
public enum VisualDiff {

    @inline(__always)
    private static func srgbToLinear(_ byte: UInt8) -> Float {
        let v = Float(byte) / 255.0
        if v <= 0.04045 { return v / 12.92 }
        return powf((v + 0.055) / 1.055, 2.4)
    }

    /// Converts an sRGB8 triple into Björn Ottosson's OKLab perceptual color space `(L, a, b)`.
    @inline(__always)
    public static func srgbToOKLab(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (L: Float, a: Float, b: Float) {
        let lr = srgbToLinear(r)
        let lg = srgbToLinear(g)
        let lb = srgbToLinear(b)

        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

        let l_ = cbrtf(max(0, l))
        let m_ = cbrtf(max(0, m))
        let s_ = cbrtf(max(0, s))

        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let b = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        return (L, a, b)
    }

    /// Computes perceptual OKLab Euclidean ΔE (plus weighted alpha delta) between two sRGB8 RGBA pixels.
    @inline(__always)
    public static func deltaE(_ p1: SIMD4<UInt8>, _ p2: SIMD4<UInt8>) -> Float {
        if p1 == p2 { return 0 }
        let c1 = srgbToOKLab(p1.x, p1.y, p1.z)
        let c2 = srgbToOKLab(p2.x, p2.y, p2.z)
        let dL = c1.L - c2.L
        let da = c1.a - c2.a
        let db = c1.b - c2.b
        let dAlpha = (Float(Int(p1.w) - Int(p2.w)) / 255.0) * 0.5
        return sqrtf(dL * dL + da * da + db * db + dAlpha * dAlpha)
    }

    /// Maps normalized perceptual error `t ∈ [0, 1]` to a high-contrast scientific heatmap color
    /// (deep charcoal → indigo → cyan → amber → crimson).
    @inline(__always)
    private static func heatmapColor(_ tRaw: Float) -> (UInt8, UInt8, UInt8) {
        let t = min(max(tRaw, 0), 1)
        let stops: [(Float, Float, Float, Float)] = [
            (0.00, 18, 22, 36),
            (0.20, 48, 72, 180),
            (0.45, 32, 196, 214),
            (0.72, 248, 206, 48),
            (1.00, 238, 42, 68),
        ]
        for i in 0..<(stops.count - 1) {
            let a = stops[i]
            let b = stops[i + 1]
            if t <= b.0 {
                let u = (t - a.0) / max(0.0001, b.0 - a.0)
                let r = a.1 + (b.1 - a.1) * u
                let g = a.2 + (b.2 - a.2) * u
                let bl = a.3 + (b.3 - a.3) * u
                return (UInt8(r.rounded()), UInt8(g.rounded()), UInt8(bl.rounded()))
            }
        }
        return (238, 42, 68)
    }

    /// Compares `expected` and `actual` frames, computing PSNR, per-channel max delta, OKLab ΔE,
    /// magenta diff visualization, and perceptual ΔE heatmap.
    public static func compare(
        expected: Frame,
        actual: Frame,
        tolerance: Int = 2,
        maxDiffPct: Double = 0.0,
        deltaEScale: Float = 0.25
    ) -> VisualDiffResult {
        let dimsMatch = (expected.width == actual.width) && (expected.height == actual.height)
        let w = max(expected.width, actual.width)
        let h = max(expected.height, actual.height)

        guard dimsMatch, w > 0, h > 0 else {
            let total = max(1, w * h)
            var mismatchRGBA = Array<UInt8>(repeating: 0, count: max(1, w) * max(1, h) * 4)
            for i in stride(from: 0, to: mismatchRGBA.count, by: 4) {
                mismatchRGBA[i] = 220
                mismatchRGBA[i + 1] = 30
                mismatchRGBA[i + 2] = 95
                mismatchRGBA[i + 3] = 255
            }
            let frame = Frame(width: max(1, w), height: max(1, h), rgba: mismatchRGBA)
            let report = VisualDiffReport(
                expectedWidth: expected.width,
                expectedHeight: expected.height,
                actualWidth: actual.width,
                actualHeight: actual.height,
                dimensionsMatch: false,
                totalPixels: total,
                differingPixels: total,
                diffPct: 100.0,
                maxChannelDelta: 255,
                psnr: 0.0,
                maxDeltaE: 1.0,
                meanDeltaE: 1.0,
                worstX: nil,
                worstY: nil,
                worstExpectedRGBA: nil,
                worstActualRGBA: nil,
                tolerance: tolerance,
                maxDiffPct: maxDiffPct,
                passed: false
            )
            return VisualDiffResult(report: report, magentaFrame: frame, heatmapFrame: frame)
        }

        let totalPixels = w * h
        var diffCount = 0
        var maxChannelDelta = 0
        var sumSquaredError: Double = 0
        var sumDeltaE: Double = 0
        var maxDeltaE: Float = 0
        var worstX: Int? = nil
        var worstY: Int? = nil
        var worstExp: [UInt8]? = nil
        var worstAct: [UInt8]? = nil

        var magentaBytes = Array<UInt8>(repeating: 0, count: totalPixels * 4)
        var heatmapBytes = Array<UInt8>(repeating: 0, count: totalPixels * 4)
        let invScale = 1.0 / max(0.001, deltaEScale)

        for y in 0..<h {
            for x in 0..<w {
                let e = expected.pixel(x: x, y: y)
                let a = actual.pixel(x: x, y: y)
                let dr = abs(Int(e.x) - Int(a.x))
                let dg = abs(Int(e.y) - Int(a.y))
                let db = abs(Int(e.z) - Int(a.z))
                let da = abs(Int(e.w) - Int(a.w))
                sumSquaredError += Double(dr * dr + dg * dg + db * db + da * da)

                let maxC = max(max(dr, dg), max(db, da))
                let dE = (maxC == 0) ? 0 : deltaE(e, a)
                sumDeltaE += Double(dE)
                if dE > maxDeltaE {
                    maxDeltaE = dE
                }

                if maxC > tolerance {
                    diffCount += 1
                    if maxC > maxChannelDelta || worstX == nil {
                        worstX = x
                        worstY = y
                        worstExp = [e.x, e.y, e.z, e.w]
                        worstAct = [a.x, a.y, a.z, a.w]
                    }
                }
                if maxC > maxChannelDelta {
                    maxChannelDelta = maxC
                }

                let idx = (y * w + x) * 4
                let luma = UInt8((Int(a.x) * 30 + Int(a.y) * 59 + Int(a.z) * 11) / 100)
                if maxC > tolerance {
                    let boost = min(255, 145 + maxC / 2)
                    magentaBytes[idx] = UInt8(boost)
                    magentaBytes[idx + 1] = 28
                    magentaBytes[idx + 2] = 115
                    magentaBytes[idx + 3] = 255
                } else {
                    let dim = UInt8(min(255, Int(luma) / 3 + 22))
                    magentaBytes[idx] = dim
                    magentaBytes[idx + 1] = dim
                    magentaBytes[idx + 2] = dim
                    magentaBytes[idx + 3] = 255
                }

                if dE <= 0.0005 {
                    let bg = UInt8(min(255, Int(luma) / 4 + 14))
                    heatmapBytes[idx] = bg
                    heatmapBytes[idx + 1] = bg
                    heatmapBytes[idx + 2] = UInt8(min(255, Int(bg) + 8))
                    heatmapBytes[idx + 3] = 255
                } else {
                    let rgb = heatmapColor(dE * invScale)
                    heatmapBytes[idx] = rgb.0
                    heatmapBytes[idx + 1] = rgb.1
                    heatmapBytes[idx + 2] = rgb.2
                    heatmapBytes[idx + 3] = 255
                }
            }
        }

        let diffPct = (Double(diffCount) / Double(totalPixels)) * 100.0
        let mse = sumSquaredError / Double(totalPixels * 4)
        let psnr = mse <= 1e-12 ? 99.0 : (10.0 * log10((255.0 * 255.0) / mse))
        let meanDeltaE = Float(sumDeltaE / Double(totalPixels))
        let passed = (diffCount == 0) || (diffPct <= maxDiffPct)

        let report = VisualDiffReport(
            expectedWidth: expected.width,
            expectedHeight: expected.height,
            actualWidth: actual.width,
            actualHeight: actual.height,
            dimensionsMatch: true,
            totalPixels: totalPixels,
            differingPixels: diffCount,
            diffPct: diffPct,
            maxChannelDelta: maxChannelDelta,
            psnr: psnr,
            maxDeltaE: maxDeltaE,
            meanDeltaE: meanDeltaE,
            worstX: worstX,
            worstY: worstY,
            worstExpectedRGBA: worstExp,
            worstActualRGBA: worstAct,
            tolerance: tolerance,
            maxDiffPct: maxDiffPct,
            passed: passed
        )
        return VisualDiffResult(
            report: report,
            magentaFrame: Frame(width: w, height: h, rgba: magentaBytes),
            heatmapFrame: Frame(width: w, height: h, rgba: heatmapBytes)
        )
    }

    /// Generates an interactive composite `Frame` for the selected `VisualDiffMode`.
    public static func composite(
        expected: Frame,
        actual: Frame,
        mode: VisualDiffMode,
        splitFraction: Float = 0.5,
        onionAlpha: Float = 0.5,
        tolerance: Int = 2
    ) -> Frame {
        switch mode {
        case .magentaDiff:
            return compare(expected: expected, actual: actual, tolerance: tolerance).magentaFrame
        case .oklabHeatmap:
            return compare(expected: expected, actual: actual, tolerance: tolerance).heatmapFrame
        case .sideBySide:
            let gap = 2
            let w = expected.width + gap + actual.width
            let h = max(expected.height, actual.height)
            var out = Array<UInt8>(repeating: 20, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let dst = (y * w + x) * 4
                    if x < expected.width {
                        if y < expected.height {
                            let p = expected.pixel(x: x, y: y)
                            out[dst] = p.x; out[dst + 1] = p.y; out[dst + 2] = p.z; out[dst + 3] = p.w
                        } else {
                            out[dst + 3] = 255
                        }
                    } else if x < expected.width + gap {
                        out[dst] = 96; out[dst + 1] = 165; out[dst + 2] = 250; out[dst + 3] = 255
                    } else {
                        let ax = x - expected.width - gap
                        if ax < actual.width && y < actual.height {
                            let p = actual.pixel(x: ax, y: y)
                            out[dst] = p.x; out[dst + 1] = p.y; out[dst + 2] = p.z; out[dst + 3] = p.w
                        } else {
                            out[dst + 3] = 255
                        }
                    }
                }
            }
            return Frame(width: w, height: h, rgba: out)

        case .swipe:
            let w = max(expected.width, actual.width)
            let h = max(expected.height, actual.height)
            let clamped = min(max(splitFraction, 0), 1)
            let splitX = Int((Float(w) * clamped).rounded())
            var out = Array<UInt8>(repeating: 0, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let dst = (y * w + x) * 4
                    if abs(x - splitX) <= 1 {
                        out[dst] = 96; out[dst + 1] = 165; out[dst + 2] = 250; out[dst + 3] = 255
                    } else if x < splitX {
                        if x < expected.width && y < expected.height {
                            let p = expected.pixel(x: x, y: y)
                            out[dst] = p.x; out[dst + 1] = p.y; out[dst + 2] = p.z; out[dst + 3] = p.w
                        } else {
                            out[dst + 3] = 255
                        }
                    } else {
                        if x < actual.width && y < actual.height {
                            let p = actual.pixel(x: x, y: y)
                            out[dst] = p.x; out[dst + 1] = p.y; out[dst + 2] = p.z; out[dst + 3] = p.w
                        } else {
                            out[dst + 3] = 255
                        }
                    }
                }
            }
            return Frame(width: w, height: h, rgba: out)

        case .onionSkin:
            let w = max(expected.width, actual.width)
            let h = max(expected.height, actual.height)
            let alpha = min(max(onionAlpha, 0), 1)
            let inv = 1.0 - alpha
            var out = Array<UInt8>(repeating: 0, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let dst = (y * w + x) * 4
                    let e = (x < expected.width && y < expected.height)
                        ? expected.pixel(x: x, y: y)
                        : SIMD4<UInt8>(0, 0, 0, 255)
                    let a = (x < actual.width && y < actual.height)
                        ? actual.pixel(x: x, y: y)
                        : SIMD4<UInt8>(0, 0, 0, 255)
                    out[dst] = UInt8((Float(e.x) * inv + Float(a.x) * alpha).rounded())
                    out[dst + 1] = UInt8((Float(e.y) * inv + Float(a.y) * alpha).rounded())
                    out[dst + 2] = UInt8((Float(e.z) * inv + Float(a.z) * alpha).rounded())
                    out[dst + 3] = UInt8((Float(e.w) * inv + Float(a.w) * alpha).rounded())
                }
            }
            return Frame(width: w, height: h, rgba: out)
        }
    }

    /// Attributes a specific pixel `(x, y)` in `scene` to the topmost covering `Primitive`,
    /// returning channel delta and primitive index/kind for click-to-blame workflows.
    public static func blamePixel(
        scene: RefScene,
        expected: Frame,
        actual: Frame,
        x: Int,
        y: Int
    ) -> PixelBlame {
        let ex = (x >= 0 && x < expected.width && y >= 0 && y < expected.height)
            ? expected.pixel(x: x, y: y)
            : SIMD4<UInt8>(0, 0, 0, 0)
        let ac = (x >= 0 && x < actual.width && y >= 0 && y < actual.height)
            ? actual.pixel(x: x, y: y)
            : SIMD4<UInt8>(0, 0, 0, 0)
        let dr = abs(Int(ex.x) - Int(ac.x))
        let dg = abs(Int(ex.y) - Int(ac.y))
        let db = abs(Int(ex.z) - Int(ac.z))
        let da = abs(Int(ex.w) - Int(ac.w))
        let maxDelta = max(max(dr, dg), max(db, da))

        let frag = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
        var blamedIdx: Int? = nil
        var blamedKind: PrimitiveKind? = nil
        for (idx, prim) in scene.primitives.enumerated().reversed() {
            if prim.kind == .layerBegin || prim.kind == .layerEnd { continue }
            let sample = RefShader.evaluatePrimitive(
                prim,
                fragCoord: frag,
                glyphs: prim.kind == .glyph ? scene.glyphAtlas(forPage: prim.glyphPage) : scene.glyphs,
                images: prim.kind == .image ? scene.imageAtlas(forPage: prim.imagePage) : scene.images,
                srgbBlend: scene.srgbBlend
            )
            if sample.w > 0 {
                blamedIdx = idx
                blamedKind = prim.kind
                break
            }
        }
        return PixelBlame(
            x: x,
            y: y,
            expected: ex,
            actual: ac,
            maxChannelDelta: maxDelta,
            primitiveIndex: blamedIdx,
            primitiveKind: blamedKind
        )
    }
}
