import RuneHeadless
import Testing

@Suite struct HeadlessCanvasImportTests {
    @Test func zoomReducerAndUnboundedGeometryAvailableWithoutStyledControls() {
        var gesture = ZoomPanGesture.idle
        let begin = zoomPanStep(&gesture, .down(view: .fit))
        #expect(begin.isEmpty)
        let effects = zoomPanStep(&gesture, .moved(travel: .init(4, 0)), threshold: zoomPanDragThreshold)
        #expect(effects == [.pan(.init(4, 0))])
        let graph = ZoomPan.unbounded()
        graph.measure(.unbounded(.init(400, 400)))
        #expect(graph.geom.bounds == .unbounded)
        #expect(graph.overflows)
        #expect(clampAxis(offset: -200, size: 100, viewport: 50) == -25)
        #expect(magnifyZoomFactor(delta: -3) == 0.01)
        #expect(wheelZoomFactor(deltaY: -10) > 1)
    }
}
