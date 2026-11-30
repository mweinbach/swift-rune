import Foundation
import Rune
import RuneMotion

/// Port of `crates/rune/examples/one_snap_proof.rs`:
/// Headless proof generator for concentric placement scenes — two primitives in the same box
/// keep the same centre and drawn size whether still, scaled, anchored, gliding on a spring,
/// or swapping between `canvas` and `icon`.
///
/// Set `RUNE_ONE_SNAP_DUMP=<dir>` to emit `frame_000.png`..`frame_209.png` and `metrics.json`.
private let redColor = Color(r: 1.0, g: 0.0, b: 0.0, a: 1.0)
private let greenColor = Color(r: 0.0, g: 1.0, b: 0.0, a: 1.0)
private let blueColor = Color(r: 0.0, g: 0.0, b: 1.0, a: 1.0)

private let ringIcon = SVGIcon(
    viewBox: 16.0,
    paths: [
        "M14.5 8C14.5 11.58985 11.58985 14.5 8 14.5C4.41015 14.5 1.5 11.58985 1.5 8C1.5 4.41015 4.41015 1.5 8 1.5C11.58985 1.5 14.5 4.41015 14.5 8Z",
    ],
    strokeWidth: 1.5
)

private let discIcon = SVGIcon(
    viewBox: 16.0,
    paths: [
        "M12 8C12 10.20914 10.20914 12 8 12C5.79086 12 4 10.20914 4 8C4 5.79086 5.79086 4 8 4C10.20914 4 12 5.79086 12 8Z",
    ],
    strokeWidth: nil
)

private func circlePts(cx: Float, cy: Float, r: Float) -> [Vec2] {
    (0..<64).map { k in
        let a = Float.pi * 2.0 * Float(k) / 64.0
        return Vec2(cx + r * cosf(a), cy + r * sinf(a))
    }
}

private func discShape(r: Float, color: Color) -> Shape {
    Shape().fill(circlePts(cx: 8.0, cy: 8.0, r: r), color: color)
}

public struct OneSnapScaledCase: Sendable {
    public var at: Vec2
    public var zoom: Float
    public var anchored: Bool
    public var onlyIconDisc: Bool

    public init(at: Vec2, zoom: Float, anchored: Bool, onlyIconDisc: Bool) {
        self.at = at
        self.zoom = zoom
        self.anchored = anchored
        self.onlyIconDisc = onlyIconDisc
    }
}

public func oneSnapScaledView(_ s: OneSnapScaledCase, _ cx: inout Cx<OneSnapScaledCase>) -> El<OneSnapScaledCase> {
    let badge: El<OneSnapScaledCase> = if s.onlyIconDisc {
        el()
            .key("badge")
            .size(16.0, 16.0)
            .child(icon(discIcon, size: 16.0).color(redColor).absolute(x: 0.0, y: 0.0))
    } else {
        el()
            .key("badge")
            .size(16.0, 16.0)
            .bg(blueColor)
            .child(icon(ringIcon, size: 16.0).color(redColor).absolute(x: 0.0, y: 0.0))
            .child(canvas(discShape(r: 4.0, color: greenColor)).size(16.0, 16.0).absolute(x: 0.0, y: 0.0))
    }
    if s.anchored {
        let page: El<OneSnapScaledCase> = col()
            .key("page")
            .size(120.0, 120.0)
            .scale(s.zoom)
            .origin(0.0, 0.0)
            .child(el().key("anchor").absolute(x: 12.0 + s.at.x, y: 10.0 + s.at.y).size(24.0, 8.0))
        let pop: El<OneSnapScaledCase> = col()
            .key("pop")
            .p(6.0)
            .bg(Color(r: 0.0, g: 0.0, b: 0.25, a: 1.0))
            .child(badge)
            .anchored("anchor", side: .bottom, align: .start, gap: 4.0)
        return col().size(160.0, 160.0).children([page, pop])
    } else {
        return col().size(160.0, 160.0).child(
            col()
                .key("scaled")
                .size(100.0, 100.0)
                .scale(s.zoom)
                .origin(0.0, 0.0)
                .child(badge.absolute(x: 14.0 + s.at.x, y: 14.0 + s.at.y))
        )
    }
}

public struct OneSnapMovingCase: Sendable {
    public var at: Vec2
    public var zoom: Float

    public init(at: Vec2, zoom: Float) {
        self.at = at
        self.zoom = zoom
    }
}

public func oneSnapMovingView(_ s: OneSnapMovingCase, _ cx: inout Cx<OneSnapMovingCase>) -> El<OneSnapMovingCase> {
    let badge: El<OneSnapMovingCase> = el()
        .key("badge")
        .size(16.0, 16.0)
        .bg(blueColor)
        .offset(s.at.x, s.at.y)
        .animate(Spring(duration: 0.45, bounce: 0.0))
        .child(icon(ringIcon, size: 16.0).color(redColor).absolute(x: 0.0, y: 0.0))
        .child(canvas(discShape(r: 4.0, color: greenColor)).size(16.0, 16.0).absolute(x: 0.0, y: 0.0))
    return col().size(120.0, 120.0).child(
        col()
            .key("stage")
            .size(96.0, 96.0)
            .scale(s.zoom)
            .origin(0.0, 0.0)
            .child(badge.absolute(x: 14.15, y: 16.35))
    )
}

public struct OneSnapSwapCase: Sendable {
    public var swapped: Bool
    public var discR: Float

    public init(swapped: Bool, discR: Float) {
        self.swapped = swapped
        self.discR = discR
    }
}

public func oneSnapSwapView(_ s: OneSnapSwapCase, _ cx: inout Cx<OneSnapSwapCase>) -> El<OneSnapSwapCase> {
    let page: El<OneSnapSwapCase> = col()
        .key("page")
        .size(120.0, 120.0)
        .scale(1.6)
        .origin(0.0, 0.0)
        .child(el().key("anchor").absolute(x: 12.2, y: 10.35).size(24.0, 8.0))
    let indicator: El<OneSnapSwapCase> = if s.swapped {
        el()
            .key("badge")
            .size(16.0, 16.0)
            .child(icon(ringIcon, size: 16.0).color(blueColor).absolute(x: 0.0, y: 0.0))
            .child(icon(discIcon, size: 16.0).color(redColor).absolute(x: 0.0, y: 0.0))
    } else {
        el()
            .key("badge")
            .size(16.0, 16.0)
            .child(icon(ringIcon, size: 16.0).color(blueColor).absolute(x: 0.0, y: 0.0))
            .child(canvas(discShape(r: s.discR, color: redColor)).size(16.0, 16.0).absolute(x: 0.0, y: 0.0))
    }
    let pop: El<OneSnapSwapCase> = col()
        .key("pop")
        .p(6.15)
        .child(indicator)
        .anchored("anchor", side: .bottom, align: .start, gap: 4.1)
    return col().size(160.0, 160.0).children([page, pop])
}

public struct OneSnapProofScene: Sendable {
    public var at: Vec2
    public var zoom: Float
    public var discR: Float
    public var swapped: Bool

    public init(at: Vec2 = .zero, zoom: Float = 1.0, discR: Float = 2.6, swapped: Bool = false) {
        self.at = at
        self.zoom = zoom
        self.discR = discR
        self.swapped = swapped
    }
}

public func oneSnapProofView(_ s: OneSnapProofScene, _ cx: inout Cx<OneSnapProofScene>) -> El<OneSnapProofScene> {
    let accent = Color(r: 0.96, g: 0.28, b: 0.24, a: 1.0)
    let ringCol = Color(r: 0.92, g: 0.94, b: 0.98, a: 1.0)
    let cardBg = Color(r: 0.08, g: 0.09, b: 0.12, a: 1.0)
    let cardBorder = Color(r: 0.20, g: 0.23, b: 0.30, a: 1.0)

    let indicator: El<OneSnapProofScene> = if s.swapped {
        el()
            .key("badge")
            .size(16.0, 16.0)
            .child(icon(ringIcon, size: 16.0).color(ringCol).absolute(x: 0.0, y: 0.0))
            .child(icon(discIcon, size: 16.0).color(accent).absolute(x: 0.0, y: 0.0))
    } else {
        el()
            .key("badge")
            .size(16.0, 16.0)
            .child(icon(ringIcon, size: 16.0).color(ringCol).absolute(x: 0.0, y: 0.0))
            .child(canvas(discShape(r: s.discR, color: accent)).size(16.0, 16.0).absolute(x: 0.0, y: 0.0))
    }

    let page: El<OneSnapProofScene> = col()
        .key("page")
        .size(90.0, 90.0)
        .scale(s.zoom)
        .animate(Spring(duration: 0.42, bounce: 0.0))
        .origin(0.0, 0.0)
        .child(
            el()
                .key("anchor")
                .absolute(x: 7.2, y: 4.35)
                .offset(s.at.x, s.at.y)
                .animate(Spring(duration: 0.55, bounce: 0.0))
                .size(20.0, 4.0)
        )

    let pop: El<OneSnapProofScene> = row()
        .key("pop")
        .p(7.15)
        .gap(6.0)
        .rounded(8.0)
        .bg(cardBg)
        .border(1.0, cardBorder)
        .child(indicator)
        .anchored("anchor", side: .bottom, align: .start, gap: 3.1)

    return col().size(80.0, 80.0).children([page, pop])
}

public struct OneSnapSummary: Sendable, Codable {
    public struct DistStats: Sendable, Codable {
        public var maxPx: Float
        public var p95Px: Float
        public var medianPx: Float
        enum CodingKeys: String, CodingKey {
            case maxPx = "max_px"
            case p95Px = "p95_px"
            case medianPx = "median_px"
        }
    }

    public struct SwapStats: Sendable, Codable {
        public var boundaryJumpPx: Float
        public var maxStepPx: Float
        public var p95StepPx: Float
        public var shapeAreaPx: Float
        public var iconAreaPx: Float
        public var discShapeAreaPx: Float
        public var discIconAreaPx: Float
        enum CodingKeys: String, CodingKey {
            case boundaryJumpPx = "boundary_jump_px"
            case maxStepPx = "max_step_px"
            case p95StepPx = "p95_step_px"
            case shapeAreaPx = "shape_area_px"
            case iconAreaPx = "icon_area_px"
            case discShapeAreaPx = "disc_shape_area_px"
            case discIconAreaPx = "disc_icon_area_px"
        }
    }

    public var stillScaled: DistStats
    public var stillAnchored: DistStats
    public var moving: DistStats
    public var swap: SwapStats
    public var framesWritten: Int

    enum CodingKeys: String, CodingKey {
        case stillScaled = "still_scaled"
        case stillAnchored = "still_anchored"
        case moving
        case swap
        case framesWritten = "frames_written"
    }
}

private func channelMoments(rgba: [UInt8], width: Int, height: Int, channel: Int) -> (center: Vec2, area: Float) {
    var sum: Double = 0
    var sx: Double = 0
    var sy: Double = 0
    for y in 0..<height {
        for x in 0..<width {
            let v = Double(rgba[(y * width + x) * 4 + channel]) / 255.0
            if v > 0 {
                sum += v
                sx += v * (Double(x) + 0.5)
                sy += v * (Double(y) + 0.5)
            }
        }
    }
    guard sum > 0 else { return (.zero, 0) }
    return (Vec2(Float(sx / sum), Float(sy / sum)), Float(sum))
}

private func percentile(_ values: [Float], _ p: Float) -> Float {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let idx = Int((Float(sorted.count - 1) * p).rounded())
    return sorted[min(max(0, idx), sorted.count - 1)]
}

private func renderFrameToRGBA<S>(
    _ rt: Runtime<S>,
    at time: Double,
    clear: SIMD4<Float>,
    gpu: OffscreenGPURenderer?
) throws -> Frame {
    var rf = rt.renderFrame(at: time)
    rf.clearColor = clear
    rf.srgbBlend = true
    if let gpu {
        return try gpu.renderOffscreen(rf)
    }
    var target = CpuBootTarget(width: rf.width, height: rf.height)
    let painter = CpuPainter(threads: 2)
    let scene = CpuBootScene(frame: rf)
    _ = try painter.paint(scene, into: &target)
    return Frame(width: rf.width, height: rf.height, rgba: target.toRGBA8Tight())
}

@main
public enum RuneOneSnapProofApp {
    @discardableResult
    public static func runProof(
        dumpDir: URL,
        gridSteps: Int = 5,
        movingFrames: Int = 90,
        swapFrames: Int = 60,
        clipFrames: Int = 210
    ) throws -> OneSnapSummary {
        try FileManager.default.createDirectory(at: dumpDir, withIntermediateDirectories: true)
        let gpu = try? OffscreenGPURenderer()

        var stillScaledErrs: [Float] = []
        var stillAnchoredErrs: [Float] = []
        var discIconArea: Float = 0
        var discShapeArea: Float = 0

        for anchored in [false, true] {
            for iy in 0..<gridSteps {
                for ix in 0..<gridSteps {
                    let at = Vec2(Float(ix) * 0.21, Float(iy) * 0.21)
                    let rt = Runtime<OneSnapScaledCase>(
                        state: OneSnapScaledCase(at: at, zoom: 1.6, anchored: anchored, onlyIconDisc: false),
                        viewport: Vec2(160.0, 160.0),
                        pixelScale: 2.0,
                        systemDark: true,
                        view: oneSnapScaledView
                    )
                    _ = rt.frame(at: 0.0)
                    let frame = try renderFrameToRGBA(rt, at: 1.0 / 120.0, clear: .zero, gpu: gpu)
                    let (ci, _) = channelMoments(rgba: frame.rgba, width: frame.width, height: frame.height, channel: 0)
                    let (cs, sArea) = channelMoments(rgba: frame.rgba, width: frame.width, height: frame.height, channel: 1)
                    let dist = hypotf(ci.x - cs.x, ci.y - cs.y)
                    if anchored {
                        stillAnchoredErrs.append(dist)
                    } else {
                        stillScaledErrs.append(dist)
                    }
                    if anchored && ix == min(1, gridSteps - 1) && iy == min(2, gridSteps - 1) {
                        discShapeArea = sArea
                        let rtDisc = Runtime<OneSnapScaledCase>(
                            state: OneSnapScaledCase(at: at, zoom: 1.6, anchored: true, onlyIconDisc: true),
                            viewport: Vec2(160.0, 160.0),
                            pixelScale: 2.0,
                            systemDark: true,
                            view: oneSnapScaledView
                        )
                        _ = rtDisc.frame(at: 0.0)
                        let discFrame = try renderFrameToRGBA(rtDisc, at: 1.0 / 120.0, clear: .zero, gpu: gpu)
                        discIconArea = channelMoments(rgba: discFrame.rgba, width: discFrame.width, height: discFrame.height, channel: 0).area
                    }
                }
            }
        }

        var movingErrs: [Float] = []
        let rtMove = Runtime<OneSnapMovingCase>(
            state: OneSnapMovingCase(at: .zero, zoom: 1.6),
            viewport: Vec2(120.0, 120.0),
            pixelScale: 2.0,
            systemDark: true,
            view: oneSnapMovingView
        )
        var moveNow = 0.0
        _ = rtMove.frame(at: moveNow)
        moveNow += 1.0 / 120.0
        _ = rtMove.frame(at: moveNow)
        rtMove.update(at: moveNow) { s, _ in s.at = Vec2(17.35, 13.65) }
        for _ in 0..<movingFrames {
            moveNow += 1.0 / 120.0
            let frame = try renderFrameToRGBA(rtMove, at: moveNow, clear: .zero, gpu: gpu)
            let (ci, _) = channelMoments(rgba: frame.rgba, width: frame.width, height: frame.height, channel: 0)
            let (cs, _) = channelMoments(rgba: frame.rgba, width: frame.width, height: frame.height, channel: 1)
            movingErrs.append(hypotf(ci.x - cs.x, ci.y - cs.y))
        }

        let rtSwap = Runtime<OneSnapSwapCase>(
            state: OneSnapSwapCase(swapped: false, discR: 2.8),
            viewport: Vec2(160.0, 160.0),
            pixelScale: 2.0,
            systemDark: true,
            view: oneSnapSwapView
        )
        var swapNow = 0.0
        _ = rtSwap.frame(at: swapNow)
        var swapCentres: [Vec2] = []
        var swapAreas: [Float] = []
        let swapBoundary = min(36, max(1, swapFrames - 1))
        for f in 0..<swapFrames {
            let u = min(max(Float(f) / 30.0, 0.0), 1.0)
            let r = 2.8 + (4.0 - 2.8) * (1.0 - powf(1.0 - u, 3.0))
            let swapped = f >= swapBoundary
            swapNow += 1.0 / 120.0
            rtSwap.update(at: swapNow) { s, _ in
                s.discR = r
                s.swapped = swapped
            }
            let frame = try renderFrameToRGBA(rtSwap, at: swapNow, clear: .zero, gpu: gpu)
            let (c, a) = channelMoments(rgba: frame.rgba, width: frame.width, height: frame.height, channel: 0)
            swapCentres.append(c)
            swapAreas.append(a)
        }
        var swapStepErrs: [Float] = []
        if swapCentres.count >= 2 {
            for i in 1..<swapCentres.count {
                swapStepErrs.append(hypotf(swapCentres[i].x - swapCentres[i - 1].x, swapCentres[i].y - swapCentres[i - 1].y))
            }
        }
        let boundaryIdx = max(0, min(swapBoundary - 1, swapStepErrs.count - 1))
        let swapJump = swapStepErrs.isEmpty ? 0 : swapStepErrs[boundaryIdx]

        let rtClip = Runtime<OneSnapProofScene>(
            state: OneSnapProofScene(),
            viewport: Vec2(80.0, 80.0),
            pixelScale: 2.0,
            systemDark: true,
            view: oneSnapProofView
        )
        var clipNow = 0.0
        _ = rtClip.frame(at: clipNow)
        let clipClear = SIMD4<Float>(0.03, 0.035, 0.045, 1.0)
        for f in 0..<clipFrames {
            clipNow += 1.0 / 120.0
            rtClip.update(at: clipNow) { s, _ in
                s.zoom = f >= 4 ? 1.6 : 1.0
                let u = min(max(Float(f - 4) / 56.0, 0.0), 1.0)
                s.discR = 2.6 + (4.0 - 2.6) * (1.0 - powf(1.0 - u, 3.0))
                s.swapped = (f >= 100 && f < 150) || f >= 185
                if f == 130 {
                    s.at = Vec2(7.35, 6.65)
                }
            }
            let frame = try renderFrameToRGBA(rtClip, at: clipNow, clear: clipClear, gpu: gpu)
            let name = String(format: "frame_%03d.png", f)
            try frame.writePNG(to: dumpDir.appendingPathComponent(name))
        }

        let summary = OneSnapSummary(
            stillScaled: .init(
                maxPx: percentile(stillScaledErrs, 1.0),
                p95Px: percentile(stillScaledErrs, 0.95),
                medianPx: percentile(stillScaledErrs, 0.50)
            ),
            stillAnchored: .init(
                maxPx: percentile(stillAnchoredErrs, 1.0),
                p95Px: percentile(stillAnchoredErrs, 0.95),
                medianPx: percentile(stillAnchoredErrs, 0.50)
            ),
            moving: .init(
                maxPx: percentile(movingErrs, 1.0),
                p95Px: percentile(movingErrs, 0.95),
                medianPx: percentile(movingErrs, 0.50)
            ),
            swap: .init(
                boundaryJumpPx: swapJump,
                maxStepPx: percentile(swapStepErrs, 1.0),
                p95StepPx: percentile(swapStepErrs, 0.95),
                shapeAreaPx: swapAreas.count > boundaryIdx ? swapAreas[boundaryIdx] : 0,
                iconAreaPx: swapAreas.count > boundaryIdx + 1 ? swapAreas[boundaryIdx + 1] : 0,
                discShapeAreaPx: discShapeArea,
                discIconAreaPx: discIconArea
            ),
            framesWritten: clipFrames
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(summary)
        try jsonData.write(to: dumpDir.appendingPathComponent("metrics.json"))
        return summary
    }

    public static func main() throws {
        guard let dir = ProcessInfo.processInfo.environment["RUNE_ONE_SNAP_DUMP"], !dir.isEmpty else {
            RuneStandardIO.error("one_snap_proof: set RUNE_ONE_SNAP_DUMP=<dir> to write frames and metrics.json\n")
            return
        }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        let summary = try runProof(dumpDir: url)
        print("one_snap_proof: \(summary.framesWritten) frames and metrics.json in \(url.path)")
    }
}
