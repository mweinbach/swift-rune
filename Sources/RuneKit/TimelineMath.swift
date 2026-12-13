#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Rune

// Match the signed, whole-frame coordinates in rune-kit-core/src/timeline. Avoid shadowing
// RuneRef.Frame and RuneMotion.TrackId in clients importing both libraries.
public typealias TimelineFrame = Int64
public typealias FrameDelta = Int64
public typealias TimelineTrackID = String
public typealias TimelineClipID = String
public typealias TimelineMarkerID = String

/// Shared defaults for timeline coordinates, snapping and track controls.
public enum TimelineDefaults {
    public static let fps: Double = 24
    public static let pxPerFrame: Double = 8
    public static let minPxPerFrame: Double = 0.05
    public static let maxPxPerFrame: Double = 120
    public static let snapThresholdPx: Float = 10
    public static let trackHeight: Float = 44
    public static let headerWidth: Float = 180
    public static let rulerHeight: Float = 28
    public static let trimHandlePx: Float = 6
    public static let minClipDuration: TimelineFrame = 1
}

public func quantizeDelta(_ value: Double) -> Int64 {
    guard value.isFinite else { return 0 }
    if value >= Double(Int64.max) { return .max }
    if value <= Double(Int64.min) { return .min }
    return Int64(value.rounded())
}

public func quantizeFrame(_ value: Double) -> Int64 {
    max(0, quantizeDelta(value))
}

public func formatFrameDelta(_ delta: Int64) -> String {
    "Δ \(delta > 0 ? "+" : "")\(delta)f"
}

public func formatTimecode(_ frame: Int64, fps: Double = TimelineDefaults.fps) -> String {
    let rate = fps.isFinite && fps >= 1 ? quantizeFrame(fps) : quantizeFrame(TimelineDefaults.fps)
    let f = max(frame, 0)
    let seconds = f / rate
    return [seconds / 3600, seconds / 60 % 60, seconds % 60, f % rate]
        .map { $0 < 10 ? "0\($0)" : String($0) }.joined(separator: ":")
}

public struct RulerTick: Equatable, Sendable {
    public let frame: Int64
    public let x: Float
    public let major: Bool
}

public func rulerMajorStepFrames(_ pxPerFrame: Double, fps: Double) -> Int64 {
    guard pxPerFrame.isFinite, pxPerFrame > 0 else { return 1 }
    let rate = fps.isFinite && fps >= 1 ? quantizeFrame(fps) : quantizeFrame(TimelineDefaults.fps)
    let minimum = 72 / pxPerFrame
    for step: Int64 in [1, 2, 5, 10, max(1, rate / 2)] where Double(step) >= minimum {
        return step
    }
    for seconds: Int64 in [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600, 7200] {
        if rate > Int64.max / seconds { return .max }
        if Double(rate * seconds) >= minimum { return rate * seconds }
    }
    let hour = Double(rate) * 3600
    return minimum.isFinite ? max(1, quantizeFrame(ceil(minimum / hour) * hour)) : .max
}

public func rulerMinorStepFrames(_ major: Int64, pxPerFrame: Double) -> Int64 {
    guard major > 1, pxPerFrame.isFinite, pxPerFrame > 0 else { return max(major, 1) }
    for divisor: Int64 in [10, 8, 6, 5, 4, 3, 2] where major % divisor == 0 {
        let minor = major / divisor
        if Double(minor) * pxPerFrame >= 10 { return minor }
    }
    return max(1, min(major, quantizeFrame(ceil(10 / pxPerFrame))))
}

public enum SnapSource: Equatable, Sendable {
    case clipStart(String), clipEnd(String), marker(String), playhead, grid

    fileprivate var priority: Int {
        switch self {
        case .playhead: 0
        case .marker: 1
        case .clipStart, .clipEnd: 2
        case .grid: 3
        }
    }
}

public struct SnapCandidate: Equatable, Sendable {
    public let frame: Int64
    public let source: SnapSource

    public init(frame: Int64, source: SnapSource) {
        self.frame = frame
        self.source = source
    }
}

public struct SnapMatch: Equatable, Sendable {
    public let frame: Int64
    public let source: SnapSource
    public let distancePx: Float
}

public struct SnapConfig: Equatable, Sendable {
    public var enabled: Bool
    public var thresholdPx: Float
    public var snapToClips: Bool
    public var snapToMarkers: Bool
    public var snapToPlayhead: Bool
    public var snapToGrid: Bool

    public init(
        enabled: Bool = true, thresholdPx: Float = TimelineDefaults.snapThresholdPx, snapToClips: Bool = true,
        snapToMarkers: Bool = true, snapToPlayhead: Bool = true, snapToGrid: Bool = true
    ) {
        self.enabled = enabled
        self.thresholdPx = thresholdPx
        self.snapToClips = snapToClips
        self.snapToMarkers = snapToMarkers
        self.snapToPlayhead = snapToPlayhead
        self.snapToGrid = snapToGrid
    }

    public func enabled(_ value: Bool = true) -> Self { var copy = self; copy.enabled = value; return copy }
    public func snapToClips(_ value: Bool = true) -> Self { var copy = self; copy.snapToClips = value; return copy }
    public func snapToMarkers(_ value: Bool = true) -> Self { var copy = self; copy.snapToMarkers = value; return copy }
    public func snapToPlayhead(_ value: Bool = true) -> Self { var copy = self; copy.snapToPlayhead = value; return copy }
    public func snapToGrid(_ value: Bool = true) -> Self { var copy = self; copy.snapToGrid = value; return copy }

    public func thresholdPx(_ value: Float) -> Self {
        guard value.isFinite else { return self }
        var copy = self
        copy.thresholdPx = max(0, value)
        return copy
    }
}

/// Compare in points before rounding to frames. Each edge is (proposed frame, original frame).
public func findBestSnap(
    _ edges: [(Double, Int64)], candidates: [SnapCandidate], pxPerFrame: Double,
    thresholdPx: Float = TimelineDefaults.snapThresholdPx, altBypass: Bool = false
) -> (delta: Int64, match: SnapMatch)? {
    guard !altBypass, thresholdPx.isFinite, thresholdPx > 0,
          pxPerFrame.isFinite, pxPerFrame > 0 else { return nil }
    var best: (Int64, SnapMatch)?
    var distance = Double.infinity
    for (raw, start) in edges where raw.isFinite {
        for candidate in candidates {
            let d = abs(Double(candidate.frame) - raw) * pxPerFrame
            guard d <= Double(thresholdPx) else { continue }
            if d < distance - 1e-6 || (abs(d - distance) <= 1e-6 &&
                candidate.source.priority < (best?.1.source.priority ?? .max)) {
                let (value, overflow) = candidate.frame.subtractingReportingOverflow(start)
                let delta = overflow ? (start > 0 ? Int64.min : Int64.max) : value
                distance = d
                best = (delta, SnapMatch(frame: candidate.frame, source: candidate.source, distancePx: Float(d)))
            }
        }
    }
    return best
}

public func frameToX(_ frame: Double, scrollFrame: Double, pxPerFrame: Double) -> Float {
    guard frame.isFinite, scrollFrame.isFinite, pxPerFrame.isFinite else { return 0 }
    return Float((frame - scrollFrame) * pxPerFrame)
}

public func xToFrameF64(_ x: Float, scrollFrame: Double, pxPerFrame: Double) -> Double {
    guard x.isFinite, scrollFrame.isFinite, pxPerFrame.isFinite, pxPerFrame > 0 else {
        return max(0, scrollFrame)
    }
    return scrollFrame + Double(x) / pxPerFrame
}

public func xToFrame(_ x: Float, scrollFrame: Double, pxPerFrame: Double) -> TimelineFrame {
    quantizeFrame(xToFrameF64(x, scrollFrame: scrollFrame, pxPerFrame: pxPerFrame))
}

public func visibleFrameRange(
    scrollFrame: Double, pxPerFrame: Double, viewportWidth: Float, overscanPx: Float = 0
) -> ClosedRange<TimelineFrame> {
    guard pxPerFrame.isFinite, pxPerFrame > 0, viewportWidth.isFinite else { return 0...0 }
    let pad = overscanPx.isFinite ? max(0, overscanPx) : 0
    let left = xToFrameF64(-pad, scrollFrame: scrollFrame, pxPerFrame: pxPerFrame)
    let right = xToFrameF64(max(0, viewportWidth) + pad, scrollFrame: scrollFrame, pxPerFrame: pxPerFrame)
    let start = quantizeFrame(floor(left))
    return start...max(start, quantizeFrame(ceil(right)))
}

/// Produces a new zoom and scroll origin while keeping the frame under the cursor fixed.
public func zoomAroundX(
    scrollFrame: Double, pxPerFrame: Double, factor: Double, anchorX: Float,
    minPxPerFrame: Double = TimelineDefaults.minPxPerFrame, maxPxPerFrame: Double = TimelineDefaults.maxPxPerFrame
) -> (scrollFrame: Double, pxPerFrame: Double) {
    let lower = minPxPerFrame.isFinite && minPxPerFrame > 0 ? minPxPerFrame : 0.01
    let upper = maxPxPerFrame.isFinite ? max(lower, maxPxPerFrame) : lower
    let scale = pxPerFrame.isFinite ? min(upper, max(lower, pxPerFrame)) : lower
    let start = scrollFrame.isFinite ? max(0, scrollFrame) : 0
    guard factor.isFinite, factor > 0 else { return (start, scale) }
    let x = anchorX.isFinite ? Double(anchorX) : 0
    let next = min(upper, max(lower, scale * factor))
    let scroll = max(0, start + x / scale - x / next)
    return (scroll.isFinite ? scroll : start, next)
}

public func computeRulerTicks(
    scrollFrame: Double, pxPerFrame: Double, viewportWidth: Float, fps: Double = TimelineDefaults.fps
) -> [RulerTick] {
    guard pxPerFrame.isFinite, pxPerFrame > 0, viewportWidth.isFinite, viewportWidth > 0 else { return [] }
    let range = visibleFrameRange(scrollFrame: scrollFrame, pxPerFrame: pxPerFrame,
                                  viewportWidth: viewportWidth, overscanPx: 2)
    let major = rulerMajorStepFrames(pxPerFrame, fps: fps)
    let minor = rulerMinorStepFrames(major, pxPerFrame: pxPerFrame)
    var frame = range.lowerBound / minor * minor
    var ticks: [RulerTick] = []
    ticks.reserveCapacity(Int(min(511, (range.upperBound - frame) / minor)) + 1)
    while frame <= range.upperBound && ticks.count < 512 {
        let x = frameToX(Double(frame), scrollFrame: scrollFrame, pxPerFrame: pxPerFrame)
        guard x <= viewportWidth + 2 else { break }
        if x >= -2 { ticks.append(RulerTick(frame: frame, x: x, major: frame % major == 0)) }
        guard frame <= Int64.max - minor else { break }
        frame += minor
    }
    return ticks
}

public struct TimelineViewport: Sendable, Equatable {
    public internal(set) var viewportSize = Vec2(800, 320)
    public internal(set) var scrollFrame: Double = 0
    public internal(set) var scrollY: Float = 0
    public internal(set) var pxPerFrame = TimelineDefaults.pxPerFrame
    public internal(set) var minPxPerFrame = TimelineDefaults.minPxPerFrame
    public internal(set) var maxPxPerFrame = TimelineDefaults.maxPxPerFrame

    public init() {}
}

extension TimelineState {
    public var scrollFrame: Double { modelViewport.scrollFrame }
    public var scrollY: Float { modelViewport.scrollY }
    public var pxPerFrame: Double { modelViewport.pxPerFrame }

    public var totalTracksHeight: Float { tracks.reduce(0) { $0 + $1.height } }
    public var contentEndFrame: Int64 {
        max(clips.lazy.map(\.end).max() ?? 0, markers.lazy.map(\.frame).max() ?? 0)
    }

    public mutating func setViewportSize(_ size: Vec2) {
        let old = viewport.viewportSize
        surfaces.prepare(size)
        let size = viewport.viewportSize
        guard old != size else { return }
        modelViewport.scrollY = min(scrollY, max(0, totalTracksHeight - size.y))
        syncIfMounted()
    }

    public mutating func setScrollY(_ y: Float) {
        guard y.isFinite else { return }
        let next = max(0, min(y, totalTracksHeight - viewport.viewportSize.y))
        guard abs(next - scrollY) > 1e-4 else { return }
        modelViewport.scrollY = next
        syncLanesShape()
    }

    public mutating func setScrollFrame(_ frame: Double) {
        guard frame.isFinite else { return }
        let next = min(max(frame, 0), Double(Int64.max))
        guard abs(next - scrollFrame) > 1e-9 else { return }
        modelViewport.scrollFrame = next
        syncIfMounted()
    }

    public mutating func setZoomLimits(_ minimum: Double, _ maximum: Double) {
        guard minimum.isFinite, maximum.isFinite, minimum > 0, maximum >= minimum else { return }
        modelViewport.minPxPerFrame = minimum
        modelViewport.maxPxPerFrame = maximum
        setPxPerFrame(pxPerFrame)
    }

    public mutating func setPxPerFrame(_ value: Double) {
        guard value.isFinite, value > 0 else { return }
        let next = min(max(value, modelViewport.minPxPerFrame), modelViewport.maxPxPerFrame)
        guard next != pxPerFrame else { return }
        modelViewport.pxPerFrame = next
        syncIfMounted()
    }

    public func frameToX(_ frame: Double) -> Float {
        RuneKit.frameToX(frame, scrollFrame: scrollFrame, pxPerFrame: pxPerFrame)
    }

    public func xToFrameF64(_ x: Float) -> Double {
        RuneKit.xToFrameF64(x, scrollFrame: scrollFrame, pxPerFrame: pxPerFrame)
    }

    public func xToFrame(_ x: Float) -> Int64 { quantizeFrame(xToFrameF64(x)) }

    @discardableResult
    public mutating func zoomAroundX(_ factor: Double, anchorX: Float) -> Bool {
        let next = RuneKit.zoomAroundX(
            scrollFrame: scrollFrame, pxPerFrame: pxPerFrame, factor: factor, anchorX: anchorX,
            minPxPerFrame: modelViewport.minPxPerFrame, maxPxPerFrame: modelViewport.maxPxPerFrame
        )
        guard abs(pxPerFrame - next.pxPerFrame) > 1e-9 || abs(scrollFrame - next.scrollFrame) > 1e-9 else {
            return false
        }
        modelViewport.pxPerFrame = next.pxPerFrame
        modelViewport.scrollFrame = min(Double(Int64.max), next.scrollFrame)
        syncIfMounted()
        return true
    }

    @discardableResult
    public mutating func zoomBy(_ factor: Double) -> Bool {
        zoomAroundX(factor, anchorX: viewport.viewportSize.x * 0.5)
    }

    @discardableResult
    public mutating func panByPx(dx: Float, dy: Float) -> Bool {
        panFrom(scrollFrame, scrollY, travel: Vec2(dx, dy))
    }

    @discardableResult
    mutating func panFrom(_ frame: Double, _ y: Float, travel: Vec2) -> Bool {
        let x = travel.x.isFinite ? frame - Double(travel.x) / pxPerFrame : frame
        let nextFrame = min(Double(Int64.max), max(0, x))
        let height = max(0, totalTracksHeight - viewport.viewportSize.y)
        let nextY = min(height, max(0, travel.y.isFinite ? y - travel.y : y))
        guard abs(scrollFrame - nextFrame) > 1e-9 || abs(scrollY - nextY) > 1e-4 else { return false }
        modelViewport.scrollFrame = nextFrame
        modelViewport.scrollY = nextY
        syncIfMounted()
        return true
    }

    @discardableResult
    public mutating func fitContent(paddingPx: Float = 16) -> Bool {
        let before = modelViewport
        let pad = paddingPx.isFinite ? max(0, paddingPx) : 0
        let width = max(16, viewport.viewportSize.x - 2 * pad)
        let end = contentEndFrame
        let scale = end > 0 ? Double(width) / Double(end) : TimelineDefaults.pxPerFrame
        modelViewport.pxPerFrame = max(before.minPxPerFrame, min(before.maxPxPerFrame, scale))
        modelViewport.scrollFrame = 0
        guard before != modelViewport else { return false }
        syncIfMounted()
        return true
    }

    public func visibleFrameRange(overscanPx: Float = 0) -> ClosedRange<Int64> {
        RuneKit.visibleFrameRange(scrollFrame: scrollFrame, pxPerFrame: pxPerFrame,
                                 viewportWidth: viewport.viewportSize.x, overscanPx: overscanPx)
    }

    public func visibleRulerTicks() -> [RulerTick] {
        computeRulerTicks(scrollFrame: scrollFrame, pxPerFrame: pxPerFrame,
                          viewportWidth: viewport.viewportSize.x, fps: fps)
    }
}
#endif
