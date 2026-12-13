import Rune
import Testing

// Compile as an application that imports only Rune, like tests/integration/motion_exports.rs.
@Suite("Public motion types")
struct PublicMotionExportTests {
    @Test func argumentsAndReturnTypesAreAvailableThroughRune() {
        let anchored = Transition.scale(0.96, anchor: Vec2(0.5, 0))
        #expect(anchored.insertion.anchor == Vec2(0.5, 0))
        let direction: Vec2 = MotionEdge.top.unitVector
        #expect(direction == Vec2(0, -1))
        let _: TransitionEffect = TransitionEffect.scale(0.9).combined(with: .opacity(0))
        let _ = Reveal(edge: .bottom, feather: 4)
        let _ = Easing.cubicBezier(CubicBezier(0.2, 0, 0, 1))
        let _ = Easing.steps(4, StepPosition.jumpEnd)
        let _ = Decay.IOS_NORMAL
        let spring = Spring.fromResponse(0.3, dampingFraction: 1)
        let _ = Anim<Float>(curve: .spring(spring), blend: Blend.additive, velocityRule: .zero)
        let prop: Anim<Float> = Curve.tweenProportional(duration: 0.1, easing: .easeOut)
        #expect(prop.blend == .proportional)
        #expect(prop.velocityRule == .zero)
        let tween = Anim<Float>(curve: .tween(duration: 0.1, easing: .easeOut))
        #expect(tween.proportional().blend == .proportional)
    }
}
