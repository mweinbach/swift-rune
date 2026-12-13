import Testing
import RuneMotion
@testable import Rune

@Suite("Drawn-layout delivery waits for moving geometry")
struct DrawnGeometryMotionTests {
    @Test func scalarSpatialTracksIncludeTiltAndPressButExcludeOpacity() {
        let id = NodeId.hash("moving")
        for prop in [Props.ROTATE_X, Props.ROTATE_Y, Props.ROTATE, Props.PRESS_SCALE,
                     Props.PRESS_OX, Props.PRESS_OY, Props.UNIFORM_SCALE, Props.OPACITY] {
            var store = AnimationStore()
            store.snap(id, prop, to: 0.4)
            store.animate(id, prop, to: 0.9, anim: .spring(.snappy))
            #expect(PaintMotionTracks(store: store).spatial.contains(id) == (prop.id != Props.OPACITY.id))
        }
    }

    @Test(arguments: [false, true])
    func childWaitsForBoundParentSizeAndOffset(native: Bool) throws {
        let width = Tween<Float>.linear(from: 50, to: 180, duration: 1)
        let offset = Tween<Vec2>.linear(from: .zero, to: Vec2(12, 14), duration: 1)
        var boxes: [[Float]] = []
        var labels: [[Float]] = []
        let rt = Runtime(state: (), viewport: Vec2(320, 220), pixelScale: 2) { _, _ in
            col().sizeFull().itemsStart().child(
                row().key("box").size(50, 30).liveWidth(width).liveOffset(offset.binding)
                    .onDrawnLayoutTx { _, rect, tx in boxes.append(rect); tx.liveOnly() }
                    .child(el().key("label").size(20, 20)
                        .onDrawnLayoutTx { _, rect, tx in labels.append(rect); tx.liveOnly() })
            )
        }
        func frame(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) }
            else { _ = rt.frame(at: time) }
        }
        frame(0)
        frame(0.02)
        boxes.removeAll()
        labels.removeAll()
        frame(0.25)
        frame(0.5)
        frame(0.75)
        for key in ["box", "label"] {
            let node = try #require(rt.flatNodes.first { $0.key == key })
            #expect(rt.rectSpringingById[node.nodeId] == true)
        }
        #expect(boxes.isEmpty)
        #expect(labels.isEmpty)
        for step in 0..<6 { frame(1.5 + Double(step) / 60) }
        #expect(boxes == [[12, 14, 180, 30]])
        #expect(labels.count == 1)
        #expect(labels.last?.first == 12)
    }
}
