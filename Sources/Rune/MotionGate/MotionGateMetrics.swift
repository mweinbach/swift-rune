import Foundation

// MARK: - Continuous Motion-Quality Metrics (`motion_gate/metrics.rs`)

/// Continuous motion-quality metrics for one recorded cell (`motion_gate::CellMetrics`).
public struct MotionGateCellMetrics: Sendable, Equatable {
    public var maxExcursionPt: Float
    public var maxStepPt: Float
    public var inkOverlapFrames: Int
    public var transientFlaps: Int
    public var hitchMsPerS: Float

    public init(
        maxExcursionPt: Float = 0.0,
        maxStepPt: Float = 0.0,
        inkOverlapFrames: Int = 0,
        transientFlaps: Int = 0,
        hitchMsPerS: Float = 0.0
    ) {
        self.maxExcursionPt = maxExcursionPt
        self.maxStepPt = maxStepPt
        self.inkOverlapFrames = inkOverlapFrames
        self.transientFlaps = transientFlaps
        self.hitchMsPerS = hitchMsPerS
    }
}

public typealias CellMetrics = MotionGateCellMetrics

/// Computes continuous motion-quality metrics for `rec` (`motion_gate::metrics`).
public func motionGateMetrics(_ rec: MotionGateRecording) -> MotionGateCellMetrics {
    let lp = MotionGateLoops.findLoops(rec)
    let parents = Set(rec.tracks.compactMap(\.parent))
    let faint = motionGateRule("faint")

    var maxExcursionPt: Float = 0.0
    var maxStepPt: Float = 0.0
    for (i, t) in rec.tracks.enumerated() {
        if lp.contains(i) {
            continue
        }
        if let (exc, _, _) = MotionGateExcursion.maxTrackExcursion(rec, t) {
            maxExcursionPt = max(maxExcursionPt, exc)
        }
        if t.frames.count >= 2 {
            for idx in 1..<t.frames.count {
                let (ka, sa) = t.frames[idx - 1]
                let (kb, sb) = t.frames[idx]
                if kb != ka + 1 || kb <= rec.start || MotionGateCheckHelpers.userInputBetween(rec, ka, kb) {
                    continue
                }
                if kb < rec.instant.count && rec.instant[kb] {
                    continue
                }
                if ((sa.flags | sb.flags) & (MotionGateSnapFlags.live | MotionGateSnapFlags.virtual)) != 0
                    || sa.op < faint
                    || sb.op < faint
                    || !MotionGateCheckHelpers.seen(sa, rec.size)
                    || !MotionGateCheckHelpers.seen(sb, rec.size) {
                    continue
                }
                let step = max(abs(sb.rect[0] - sa.rect[0]), abs(sb.rect[1] - sa.rect[1]))
                maxStepPt = max(maxStepPt, step)
            }
        }
    }

    let inkOverlapFrames = MotionGateOverlap.overlapFrames(rec)
    let transientFlaps = MotionGateTransientDwell.transientFlapCount(rec, loops: lp, parents: parents)

    let hitchMsPerS: Float
    if rec.frameCpuMs.isEmpty || rec.hz <= 0.0 {
        hitchMsPerS = 0.0
    } else {
        let budgetMs = Float(1000.0 / rec.hz)
        let durationS = Float(Double(rec.frameCpuMs.count) / rec.hz)
        let overrun: Float = rec.frameCpuMs.reduce(0.0) { acc, ms in acc + max(0.0, ms - budgetMs) }
        hitchMsPerS = durationS > 0.0 ? overrun / durationS : 0.0
    }

    return MotionGateCellMetrics(
        maxExcursionPt: maxExcursionPt,
        maxStepPt: maxStepPt,
        inkOverlapFrames: inkOverlapFrames,
        transientFlaps: transientFlaps,
        hitchMsPerS: hitchMsPerS
    )
}
