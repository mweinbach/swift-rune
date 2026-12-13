import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Hover changes across a tree commit")
struct HoverCarryTests {
    private struct State {
        var expanded = false
        var inert = false
        var keepScope = true
    }

    private func makeRuntime() -> Runtime<State> {
        let runtime = Runtime(state: State(), viewport: Vec2(180, 120)) { state, _ in
            let instant = Anim<Float>.instant
            let motion = state.expanded ? instant : Anim<Float>(curve: .linear(0.4))
            let badge: El<State> = el().key("badge").size(12, 12).bg(.white)
                .groupOpacity(0.1, 1).groupMotion(motion, motion)
                .groupScale(state.expanded ? 1.4 : 1.1)
            var tile: El<State> = row().key("tile").size(90, 40).bg(.black).inert(state.inert)
            if state.keepScope {
                tile = tile.hover(.white).hoverGroup().hoverScale(state.expanded ? 1.25 : 1.1)
                    .hoverMotion(motion, motion)
            }
            var content: El<State> = col().key("list").wFull().child(tile.child(badge))
                .child(el().key("other").size(90, 40).bg(.black).hover(.white).hoverScale(1.3))
            if state.expanded { content = content.child(el().key("appended").size(90, 15)) }
            content = content.child(el().key("spacer").size(90, 240))
            return col().sizeFull().child(col().size(180, 120).key("scroll").scroll(ScrollSpec()).child(content))
        }
        runtime.frame(at: 0)
        return runtime
    }

    @Test func survivingHoverGroupAndScaleUseTheNewCurvesBeforePaint() throws {
        let rt = makeRuntime()
        let tile = try #require(rt.flatNodes.first { $0.key == "tile" }?.nodeId)
        let badge = try #require(rt.flatNodes.first { $0.key == "badge" }?.nodeId)
        #expect(rt.hoverOrderMatchesPaint)
        rt.pointerPosition = Vec2(20, 20)
        rt.update(at: 0) { state, _ in state.expanded = true }
        _ = rt.stepToFrameOutputScaled(at: 0.016)
        // The newly committed tree has not been painted. A second
        // hit-test cannot yet have retargeted any of these tracks.
        #expect(!rt.hoverOrderMatchesPaint && rt.carriedInteraction.isEmpty)
        #expect(rt.hoverTarget(tile) == 1)
        #expect(rt.liveStore.get(Runtime<State>.hoverTrackId(tile), Runtime<State>.hoverProp) == 1)
        #expect(rt.scene.get(badge, Props.GROUP_LIT) == 1)
        #expect(rt.scene.get(tile, Props.HOVER_SCALE) == 1.25)
        #expect(rt.scene.get(badge, Props.GROUP_SCALE) == 1.4)
        #expect(rt.hoverHold.activeTracks.contains(tile) && rt.hoverHold.activeTracks.contains(badge))
    }

    @Test func staleEnterCannotReviveRemovedScopeInertSubtreeOrDepartingPointer() throws {
        for reason in 0...3 {
            let rt = makeRuntime()
            let tile = try #require(rt.flatNodes.first { $0.key == "tile" }?.nodeId)
            let badge = try #require(rt.flatNodes.first { $0.key == "badge" }?.nodeId)
            rt.pointerPosition = Vec2(20, 20)
            rt.carryInteraction()
            let first = rt.carriedInteraction.count
            #expect(first == 4)
            rt.carryInteraction()
            #expect(rt.carriedInteraction.count == first)
            rt.update(at: 0) { state, _ in
                state.expanded = true
                state.inert = reason == 0
                state.keepScope = reason != 1
            }
            if reason == 2 { rt.pointerPosition = Vec2(-10_000, -10_000) }
            rt.withPointerTelemetry(reason == 3 ? .touch(42) : .mouse) {
                _ = rt.stepToFrameOutputScaled(at: 0.016)
            }
            #expect(rt.carriedInteraction.isEmpty)
            #expect(rt.hoverTarget(tile) == 0)
            #expect((rt.scene.store.target(badge, Props.GROUP_LIT) ?? 0) == 0)
            #expect((rt.scene.store.target(tile, Props.HOVER_SCALE) ?? 1) == 1)
            #expect((rt.scene.store.target(badge, Props.GROUP_SCALE) ?? 1) == 1)
        }
    }

    @Test func handCarryAllowsExitsAndDefersNewEntriesInBothAxes() throws {
        for horizontal in [false, true] {
            let rt = makeRuntime()
            let tile = try #require(rt.flatNodes.first { $0.key == "tile" }?.nodeId)
            let other = try #require(rt.flatNodes.first { $0.key == "other" }?.nodeId)
            let scroll = try #require(rt.flatNodes.first { $0.key == "scroll" })
            rt.pointerMove(to: Vec2(20, 20), at: 0)
            rt.frame(at: 0.1)
            #expect(rt.hoverTarget(tile) == 1)
            if horizontal {
                rt.slice2State.scrollHorizontalVelocities[scroll.path] = 120
                rt.slice2State.touchScroll = .coasting(id: scroll.nodeId, horizontal: true)
            } else {
                rt.armHandScroll(path: scroll.path, at: rt.currentTime)
            }
            rt.pointerPosition = Vec2(20, 60)
            rt.carryInteraction()
            #expect(rt.carriedInteraction.contains { $0.id == tile && !$0.on })
            #expect(!rt.carriedInteraction.contains { $0.id == other || $0.on })
            rt.update(at: 0.1) { state, _ in state.expanded = true }
            _ = rt.stepToFrameOutputScaled(at: 0.1)
            #expect(rt.hoverTarget(tile) == 0)
            #expect(rt.hoverTarget(other) == 0)
            #expect(!rt.scene.store.has(other, Props.HOVER_SCALE))
            #expect(rt.carriedInteraction.isEmpty)
        }
    }
}
