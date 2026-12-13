// crates/rune/src/runtime/paint/cycle/step.rs
import Foundation

/// The prediction is consumed by the next ordinary frame. This belongs to
/// one runtime, so checking several windows never mixes their samples.
final class LoopStepCheck {
    struct Prediction {
        let wall: Double
        let animation: Double
        let instances: [RenderInstance]
    }

    struct Difference: Equatable {
        let count: UInt
        let worst: Float
    }

    private static let enabled = ProcessInfo.processInfo.environment["RUNE_LOOP_CHECK"] == "1"
    static func fromEnvironment() -> LoopStepCheck? {
        enabled ? LoopStepCheck(detail: ProcessInfo.processInfo.environment["RUNE_LOOP_CHECK_DETAIL"] != nil) : nil
    }

    let detail: Bool
    var prediction: Prediction?
    private(set) var difference: Difference?
    /// The CPU capture path projects the production commands through RuneRef.
    /// Retain them only while an instance comparison is requested.
    var referenceFrame: RenderFrame?

    init(detail: Bool = false) { self.detail = detail }

    func begin() {
        prediction = nil
        difference = nil
    }

    func painted(_ frame: borrowing RenderFrame) {
        guard let prediction else { return }
        self.prediction = nil
        difference = Self.compare(prediction.instances, frame.instances, detail: detail)
    }

    func take() -> Difference? {
        defer { begin() }
        return difference
    }

    static func compare(_ stepped: [RenderInstance], _ ordinary: [RenderInstance],
                        detail: Bool = false) -> Difference {
        guard stepped.count == ordinary.count else {
            return Difference(count: .max, worst: .infinity)
        }
        var count: UInt = 0
        var worst: Float = 0
        for i in stepped.indices {
            let a = stepped[i], b = ordinary[i]
            if a == b { continue }
            var delta: Float = a.fade == b.fade ? 0 : .infinity
            func inspect(_ x: SIMD4<Float>, _ y: SIMD4<Float>) {
                for lane in 0..<4 {
                    // Same reduction as Rust f32::max, which ignores NaN.
                    let d = abs(x[lane] - y[lane])
                    if d > delta { delta = d }
                }
            }
            inspect(a.rect, b.rect)
            inspect(a.radii, b.radii)
            inspect(a.fill, b.fill)
            inspect(a.border, b.border)
            inspect(a.params, b.params)
            inspect(a.uv, b.uv)
            inspect(a.clip, b.clip)
            worst = max(worst, delta)
            if delta > 1e-3 {
                count += 1
                if detail {
                    RuneStandardIO.error("rune: loop check: instance \(i) (kind \(b.params.y)) step \(a) frame \(b)\n")
                }
            }
        }
        return Difference(count: count, worst: worst)
    }
}

extension Runtime {
    /// Compare a single virtual-clock step with a full paint. The ordinary
    /// frame advances once even if prediction cannot handle the current work.
    public func loopStepCheckedHeadless(dt: Double) -> Result<(count: UInt, worst: Float), LoopStepRefusal> {
        let old = loopCheck
        let check = old ?? LoopStepCheck()
        loopCheck = check
        defer { loopCheck = old }
        check.begin()
        // The reference path normally discards GPU instances. Recreate the
        // prior commands from mounted poses without advancing the view or time.
        let initial = check.referenceFrame ?? lastFrameOutput.map { output in
            RuntimeIdScope.$current.withValue(runtimeId) {
                buildRenderFrame(frameOut: output, now: lastScaledAnimNow, publishHitGeometry: true,
                                 fromMountedScene: true, referenceProjection: true)
            }
        }
        var refusal = LoopStepRefusal("no loop")
        if var predicted = initial {
            switch loopStep(frame: &predicted, dt: dt) {
            case .failure(let why): refusal = why
            case .success: refusal = LoopStepRefusal("the step ran unchecked")
            }
        }
        frameStep(dt: dt.isFinite ? max(0, dt) : 0)
        if let result = check.take() { return .success((result.count, result.worst)) }
        return .failure(refusal)
    }

    /// Consumes the result once, including on a refusal without a prediction.
    func loopChecked() -> LoopStepCheck.Difference? { loopCheck?.take() }
}
