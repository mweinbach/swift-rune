import RuneMotion

let motionBlurProp = Prop<Vec2>(id: PropId(108), propClass: .other, name: "motion-blur")
let motionBlurAffineProp = Prop<RuneMotion.Corners>(id: PropId(109), propClass: .other, name: "motion-blur-affine")

public extension El {
    /// Bind a directional shutter smear without rebuilding the view.
    func liveMotionBlur(_ binding: Binding<Vec2>) -> Self { bindLive(.motionBlur, binding) }
    func liveMotionBlur(_ live: Live<Vec2>) -> Self { liveMotionBlur(Binding(live: live)) }

    /// Bind translation (points), clockwise angle (radians) and fractional
    /// scale change. Translation adds to any directional binding on this node.
    func liveMotionBlurAffine(_ binding: Binding<SIMD4<Float>>) -> Self { bindLive(.motionBlurAffine, binding) }
    func liveMotionBlurAffine(_ live: Live<SIMD4<Float>>) -> Self { liveMotionBlurAffine(Binding(live: live)) }
}

extension Runtime {
    internal func presentedMotionBlur(_ el: borrowing El<State>, path: String) -> SIMD4<Float> {
        var result = SIMD4<Float>.zero
        for binding in el.liveBindings {
            switch binding.target {
            case .motionBlur:
                let key = LiveKey(path: path, target: .motionBlur)
                if let value = liveStore.get(key.id, motionBlurProp) {
                    result.x += value.x
                    result.y += value.y
                }
            case .motionBlurAffine:
                let key = LiveKey(path: path, target: .motionBlurAffine)
                if let value = liveStore.get(key.id, motionBlurAffineProp) {
                    result += SIMD4<Float>.decodeLiveLanes(value.toLanes())
                }
            default: continue
            }
        }
        return result
    }
}
