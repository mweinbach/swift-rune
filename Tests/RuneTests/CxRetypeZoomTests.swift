import Testing
@testable import Rune

@Suite("Nested view settings, viewport dependencies and host units", .serialized)
struct CxRetypeZoomTests {
    @Test func forwardingAContextDoesNotReadTheViewportOrDiscardFocusSettings() {
        var parent = Cx<Void>(viewport: Vec2(100, 90), focusedKey: "f", hoveredKey: "h", pressedKey: "p")
        parent.tabIntoView()
        parent.optionTab()
        parent.markTexts([.new("a", 0..<1, "a")])
        var child: Cx<Int> = parent.retype()
        #expect(child.tabIntoViewEnabled && child.optionTabEnabled && !child.focusIntoPopoversEnabled)
        #expect(child.snapshotFocusedKey == "f" && child.snapshotHoveredKey == "h" && child.snapshotPressedKey == "p")
        #expect(!parent.layoutCollector.viewportRead && !parent.layoutCollector.windowSizeRead)
        child.tabIntoView(false)
        child.focusIntoPopovers()
        child.zoom(1.25)
        child.markTexts([.new("b", 0..<1, "b")])
        parent.absorb(child)
        #expect(parent.envState.markedTexts.map(\.path) == ["a", "b"])
        #expect(!parent.tabIntoViewEnabled && parent.optionTabEnabled && parent.focusIntoPopoversEnabled)
        #expect(parent.envState.zoom == 1.25)
        #expect(!parent.layoutCollector.viewportRead)
        let size = child.windowSize()
        #expect(size.0 == 100 && size.1 == 90)
        #expect(!parent.layoutCollector.viewportRead && parent.layoutCollector.windowSizeRead)
        #expect(child.viewport == Vec2(100, 90))
        #expect(parent.layoutCollector.viewportRead)
    }

    @Test func viewZoomSeparatesNativeWindowAndLogicalPointerCoordinates() {
        let runtime = Runtime(state: Float(1.25), viewport: Vec2(200, 100), pixelScale: 1.5) { zoom, cx in
            var nested: Cx<Bool> = cx.retype()
            nested.zoom(zoom)
            cx.absorb(nested)
            return col().wFull().hFull()
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.zoom() == 1.25 && runtime.windowViewport() == Vec2(200, 100))
        #expect(runtime.windowScale() == 1.5 && runtime.inputScale() == 1.875)
        #expect(runtime.viewport == Vec2(160, 80))
        #expect(runtime.inputPoint(fromWindow: Vec2(50, 25)) == Vec2(40, 20))
        #expect(runtime.toWindow([40, 20, 80, 12]) == [50, 25, 100, 15])
        runtime.setWindowViewport(Vec2(375, 250), pixelScale: 2)
        _ = runtime.frame(at: 0.05)
        #expect(runtime.viewport == Vec2(300, 200) && runtime.inputScale() == 2.5)
        for (i, k) in [Float(-1), .nan, .infinity, -.infinity, 22].enumerated() {
            runtime.update { value, _ in value = k }
            _ = runtime.frame(at: 0.1 * Double(i + 1))
            #expect(runtime.zoom() == (k.isFinite ? min(max(k, 0.1), 10) : 1))
            #expect(runtime.windowViewport() == Vec2(375, 250) && runtime.windowScale() == 2)
        }
    }
}
