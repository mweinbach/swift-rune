import RuneHeadless
import Testing

@Suite("Headless Dock model without styled imports")
struct HeadlessDockImportTests {
    @Test func rootAndLeafZones() {
        var dock = DockLayout<String>.empty()
        let zones = DockZoneConfig().outerEdgeBand(16)
        let bounds: SIMD4<Float> = [10, 20, 600, 400]
        let point = resolveDropTarget(dock, rootRect: bounds, point: .init(14, 30), config: zones)
        #expect(point == .empty)
        #expect(dock.applyDrop("editor", target: .empty, incomingRatio: 0.25) == .inserted)
        let target = resolveDropTarget(dock, rootRect: bounds, point: .init(14, 80), config: zones)
        #expect(target == .outer(.left))
        dock.dockAtRoot("project", edge: .left, incomingRatio: 0.25)
        #expect(dock.panes == ["project", "editor"])
        #expect(dock.splitRatio(.root) == 0.25)
        let path: DockPath = [.first]
        #expect(dock.findPane("project") == path)
        #expect(DEFAULT_MIN_RATIO == 0.05 && DEFAULT_MAX_RATIO == 0.95)
        #expect(clampDockRatio(.nan) == DEFAULT_SPLIT_RATIO)
    }
}
