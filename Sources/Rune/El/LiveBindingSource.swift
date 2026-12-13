import RuneMotion

/// Anything that can supply a typed live binding to an element. Both
/// gradient stops may independently be live values, tweens or bindings.
public protocol LiveBindingSource<Value> {
    associatedtype Value: LiveValue
    var binding: Binding<Value> { get }
}

extension Live: LiveBindingSource {}
extension Tween: LiveBindingSource {}
extension Binding: LiveBindingSource {
    public var binding: Binding<T> { self }
}

extension El {
    public func liveOpacity(_ source: some LiveBindingSource<Float>) -> Self { liveOpacity(source.binding) }
    public func liveScale(_ source: some LiveBindingSource<Float>) -> Self { liveScale(source.binding) }
    public func liveBlur(_ source: some LiveBindingSource<Float>) -> Self { liveBlur(source.binding) }
    public func liveConicAngle(_ source: some LiveBindingSource<Float>) -> Self { liveConicAngle(source.binding) }
    public func liveDashPhase(_ source: some LiveBindingSource<Float>) -> Self { liveDashPhase(source.binding) }
    public func liveOffset(_ source: some LiveBindingSource<Vec2>) -> Self { liveOffset(source.binding) }
    public func liveFill(_ source: some LiveBindingSource<Color>) -> Self { liveFill(source.binding) }
    public func liveRect(_ source: some LiveBindingSource<MotionRect>) -> Self { liveRect(source.binding) }
    public func liveTrim(_ source: some LiveBindingSource<Vec2>) -> Self { liveTrim(source.binding) }
    public func liveTextColor(_ source: some LiveBindingSource<Color>) -> Self { liveTextColor(source.binding) }
    public func liveBorder(_ source: some LiveBindingSource<Color>) -> Self { liveBorder(source.binding) }
    public func liveShadow(_ source: some LiveBindingSource<Color>) -> Self { liveShadow(source.binding) }

    public func liveGradient(
        _ top: some LiveBindingSource<Color>, _ bottom: some LiveBindingSource<Color>
    ) -> Self {
        liveGradient(top.binding, bottom.binding)
    }

    /// A tween exposes its current value on the window's own clock.
    public func liveRangeValue(_ tween: Tween<Float>) -> Self { liveRangeValue(tween.binding) }

    public func liveRotation(_ tween: Tween<Float>) -> Self { liveRotation(tween.binding) }
    public func liveRotateY(_ tween: Tween<Float>) -> Self { liveRotateY(tween.binding) }
    public func liveRotateX(_ tween: Tween<Float>) -> Self { liveRotateX(tween.binding) }
    public func liveWFrac(_ tween: Tween<Float>) -> Self { liveWFrac(tween.binding) }
    public func liveHFrac(_ tween: Tween<Float>) -> Self { liveHFrac(tween.binding) }

    public func liveScaleScreen(_ tween: Tween<Float>, _ mode: ScreenScale) -> Self {
        liveScaleScreen(tween.binding, mode)
    }

    public func liveMotionBlur(_ tween: Tween<Vec2>) -> Self { liveMotionBlur(tween.binding) }
    public func liveMotionBlurAffine(_ tween: Tween<SIMD4<Float>>) -> Self {
        liveMotionBlurAffine(tween.binding)
    }
}
