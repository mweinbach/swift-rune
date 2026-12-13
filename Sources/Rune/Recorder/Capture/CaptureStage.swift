extension CaptureAnalysis {
    /// Aspect-preserving projection shared by the stage, pointer hit testing
    /// and hosts that embed the offline inspector.
    public struct StageTransform: Sendable, Equatable {
        public let viewport: SIMD2<Float>
        public let scale: Float
        public let offset: SIMD2<Float>
        public static let minimumHitSlopPt: Float = 2

        public static func fit(viewport: SIMD2<Float>, stage: SIMD2<Float>, pad: Float) -> Self {
            let width = viewport.x.isFinite && viewport.x > 0 ? viewport.x : 800
            let height = viewport.y.isFinite && viewport.y > 0 ? viewport.y : 600
            let effective = SIMD2(width, height)
            let available = SIMD2(max(1, stage.x - 2 * pad), max(1, stage.y - 2 * pad))
            let scale = max(0.01, min(available.x / width, available.y / height))
            return .init(viewport: effective, scale: scale, offset: (stage - effective * scale) * 0.5)
        }

        public func viewportToStage(_ rect: SIMD4<Float>) -> SIMD4<Float> {
            rect * scale + SIMD4(offset.x, offset.y, 0, 0)
        }

        public func pointToStage(_ point: SIMD2<Float>) -> SIMD2<Float> {
            offset + point * scale
        }

        public func stageToViewport(_ point: SIMD2<Float>) -> SIMD2<Float>? {
            guard scale.isFinite, scale > 0, point.x.isFinite, point.y.isFinite else { return nil }
            let result = (point - offset) / scale
            let pad = Self.minimumHitSlopPt
            guard result.x.isFinite, result.y.isFinite, result.x >= -pad, result.y >= -pad,
                  result.x <= viewport.x + pad, result.y <= viewport.y + pad else { return nil }
            return result
        }

        public var viewportStageRect: SIMD4<Float> {
            viewportToStage(SIMD4(0, 0, viewport.x, viewport.y))
        }
    }

    public func hitTestStage(
        localFrame: Int?, point: SIMD2<Float>, transform: StageTransform
    ) -> [UInt32] {
        let boxes = localFrame.flatMap { isRewindDisabled ? nil : frameElements($0) } ?? freezeTimeBoxes()
        return Self.hitTestBoxes(boxes, point: point, transform: transform)
    }

    public static func hitTestBoxes(
        _ boxes: [ElementState], point: SIMD2<Float>, transform: StageTransform
    ) -> [UInt32] {
        guard let p = transform.stageToViewport(point) else { return [] }
        let slop = StageTransform.minimumHitSlopPt
        var hits: [(area: Float, id: UInt32)] = []
        for element in boxes {
            let rect = element.shot.rectPt
            let w = max(0, rect.z), h = max(0, rect.w)
            let sx = w < 2 * slop ? slop : 0, sy = h < 2 * slop ? slop : 0
            if p.x >= rect.x - sx && p.x <= rect.x + w + sx && p.y >= rect.y - sy && p.y <= rect.y + h + sy {
                hits.append((w * h, element.id))
            }
        }
        hits.sort { $0.area == $1.area ? $0.id < $1.id : $0.area < $1.area }
        return hits.map(\.id)
    }
}
