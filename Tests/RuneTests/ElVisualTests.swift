import Testing
@testable import Rune

@Suite("Packed element paint")
struct ElVisualTests {
    @Test func plainPaintHasNoBoxOrGeneralExtras() {
        var node: El<Void> = el().bg(.white).continuousRounded(4).opacity(0.5)
        #expect(MemoryLayout<ElVisual>.stride <= 32)
        #expect(node.corners == .all(-4))
        #expect(node.background == .white && node.opacity == 0.5)
        node.borderWidth = 0
        node.borderColor = .transparent
        node.pressBg = nil
        node.hoverBg = nil
        #expect(node.visual.boxIdentity == nil)
        #expect(node._cold == nil)
    }

    @Test func boxCopiesOnlyWhenAnAuthoredValueChanges() {
        let original: El<Int> = el().border(2, .white).hover(.black).press(.white).corners(1, 2, 3, 4)
        let identity = original.visual.boxIdentity
        #expect(identity != nil)
        #expect(original._cold == nil)
        #expect(original.opensHoverScope)
        var copy = original.bg(.black).opacity(0.6).rounded(6)
        copy.hoverBg = .black
        copy.pressBg = .white
        copy.borderColor = .white
        copy.borderWidth = 2
        #expect(copy.visual.boxIdentity == identity)
        #expect(copy.corners == .all(6))
        copy.borderWidth += 1
        #expect(copy.visual.boxIdentity != identity)
        #expect(original.borderWidth == 2)
        #expect(original.corners == Corners(1, 2, 3, 4))
        #expect(copy.hoverBg == .black && copy.pressBg == .white && copy.borderColor == .white)
        copy.corners.topLeft = 9
        #expect(copy.corners == Corners(9, 6, 6, 6))
        copy.hoverBg = nil
        #expect(!copy.opensHoverScope)
        #expect(original.opensHoverScope)
    }

    @Test func interactiveStylesSurviveStateMappingAndDifferInMemoVerification() {
        let child: El<Int> = el().hover(.white).press(.transparent)
        var parent: El<String> = child.mapState(get: { 1 }, set: { _ in })
        #expect(parent.visual.boxIdentity == child.visual.boxIdentity)
        #expect(parent.hoverBg == .white && parent.pressBg == .transparent)
        parent.pressBg = nil
        #expect(child.pressBg == .transparent)
        #expect(parent.pressBg == nil)
        #if DEBUG
        #expect(MemoDifference.first(child, child.hover(.black), state: 1)?.kind == "visuals")
        #expect(MemoDifference.first(child, child.press(.white), state: 1)?.kind == "visuals")
        #expect(MemoDifference.first(child, child, state: 1) == nil)
        #endif
    }

    @Test func bitExactRadiiAndIndependentGeneralState() {
        let node: El<Void> = el().corners(0, -0.0, 0, 0).onClick { _ in }
        #expect(node.corners.topLeft.bitPattern == Float(0).bitPattern)
        #expect(node.corners.topRight.bitPattern == Float(-0.0).bitPattern)
        var copy = node
        copy.corners = .all(.nan)
        #expect(copy.corners.bottomLeft.isNaN)
        #expect(copy._cold === node._cold)
        #expect(copy.visual.boxIdentity != node.visual.boxIdentity)
        let updated = node.onClick { _ in }
        #expect(updated.visual.boxIdentity == node.visual.boxIdentity)
        #expect(updated._cold !== node._cold)
    }
}
