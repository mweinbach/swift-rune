// SPDX-License-Identifier: MIT
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Compositor-owned overlay geometry")
struct OverlayLayerConfigureTests {
    @Test func toplevelAndPlacedCapabilitiesReflectTheActualInputMode() {
        for mode: OverlayInput in [.none, .all, .regions] {
            let caps = OverlayCapabilities.toplevel(input: mode)
            #expect(caps.placement == .unsupported)
            #expect(caps.alwaysOnTop == .unsupported)
            #expect(caps.nonactivatingKeys == .unsupported)
            #expect(caps.globalPointer == .unsupported)
            #expect(caps.captureExclusion == .unsupported)
            #expect(caps.idleInhibit == .unsupported)
            #expect(caps.shortcutsInhibit == .unsupported)
            #expect(caps.outside == .unsupported)
            #expect(caps.clickThrough == (mode == .regions ? .unsupported : .supported))
        }
        let caps = OverlayCapabilities.placed(captureExclusion: .requested, nonactivatingKeys: .supported,
                                              globalPointer: .unsupported)
        #expect(caps.captureExclusion == .requested)
        #expect(caps.placement == .supported)
        #expect(caps.alwaysOnTop == .supported)
        #expect(caps.clickThrough == .supported)
    }

    @Test func onlyTheActiveLayerCanAttachAndOnlyOnce() {
        var state: OverlayLayerConfigure = .idle
        #expect(state.step(.scale(.integer(2))) == nil)
        #expect(state.step(.configured(width: 100, height: 50, scale: nil)) == nil)
        #expect(state.step(.closed) == nil)
        #expect(state.step(.cancel) == nil)
        #expect(state == .idle)
        #expect(state.step(.start(.integer(0))) == nil)
        #expect(state == .configuring(.integer(1)))
        #expect(state.step(.scale(.integer(2))) == nil)
        #expect(state.step(.configured(width: 320, height: 64, scale: nil))
            == .attach(width: 320, height: 64, scale: .integer(2)))
        #expect(state == .idle)
        #expect(state.step(.configured(width: 321, height: 70, scale: nil)) == nil)
        _ = state.step(.start(.fractional(240)))
        _ = state.step(.scale(.fractional(180)))
        #expect(state.step(.configured(width: 1241, height: 40, scale: .fractional(150)))
            == .attach(width: 1241, height: 40, scale: .fractional(150)))
        #expect(state == .idle)
    }

    @Test func outputRemovalClosureReplacementAndCancellationAreDistinct() {
        var state: OverlayLayerConfigure = .idle
        _ = state.step(.start(.integer(1)))
        #expect(state.step(.start(.integer(2))) == .dropLayer)
        #expect(state == .configuring(.integer(2)))
        #expect(state.step(.outputGone) == .outputGone)
        #expect(state.step(.outputGone) == nil)
        _ = state.step(.start(.integer(1)))
        #expect(state.step(.closed) == .failClosed)
        #expect(state == .idle)
        _ = state.step(.start(.integer(1)))
        #expect(state.step(.cancel) == .dropLayer)
        #expect(state.step(.cancel) == nil)
    }
}

extension OverlayLayerConfigureTests {
    private func makePanel(_ owner: GpuLossLatch) -> OverlayHandle<Int> {
        let spec = OverlaySpec(name: "dock", size: Vec2(120, 40), makeState: { 0 }) { _, _ in
            el().sizeFull().bg(.white)
        }
        return OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true, gpuLossLatch: owner)
    }

    @Test func pendingConfigureIsFramelessAndHideDropsTheRole() {
        let panel = makePanel(GpuLossLatch())
        panel.show()
        #expect(!panel.isFrameless)
        panel.stepLayerConfigure(.start(.integer(2)))
        #expect(panel.configuringLayer && panel.isFrameless)
        panel.hide()
        #expect(!panel.configuringLayer && !panel.isVisible && panel.isFrameless)
        #expect(panel.stepLayerConfigure(.configured(width: 120, height: 40, scale: nil)) == nil)
        panel.show()
        panel.stepLayerConfigure(.start(.integer(1)))
        #expect(panel.stepLayerConfigure(.configured(width: 123, height: 0, scale: nil)) ==
                .attach(width: 123, height: 0, scale: .integer(1)))
        #expect(!panel.isFrameless && !panel.configuringLayer)
        panel.close()
    }

    @Test func terminalLossWhileConfiguringDoesNotAnnounceAReadySurface() {
        let owner = GpuLossLatch(), panel = makePanel(owner)
        panel.show()
        panel.stepLayerConfigure(.start(.integer(2)))
        owner.recordDeviceLost(destroyed: false, message: "removed while configuring")
        #expect(panel.pollTerminalGpuLoss())
        #expect(!panel.configuringLayer && !panel.isVisible && panel.isFrameless)
        #expect(panel.availability == .unavailable)
        #expect(panel.failure == "removed while configuring")
        #expect(panel.stepLayerConfigure(.configured(width: 123, height: 20, scale: nil)) == nil)
    }

    @Test func lostExplicitOutputIsNotARequestForThePrimary() {
        let a = DisplayId(native: .wayland(17)), b = DisplayId(native: .wayland(42))
        let displays = [DisplayInfo(id: a), DisplayInfo(id: b)]
        #expect(WaylandOverlayOutput.resolve(.id(b), connected: displays) == .output(1))
        #expect(WaylandOverlayOutput.resolve(.native(.wayland(17)), connected: displays) == .output(0))
        #expect(WaylandOverlayOutput.resolve(.id(b), connected: [displays[0]]) == .gone)
        #expect(WaylandOverlayOutput.resolve(.native(.wayland(18)), connected: displays) == .gone)
        #expect(WaylandOverlayOutput.resolve(.underPointer, connected: displays, underPointer: 2) == .any)
        #expect(WaylandOverlayOutput.resolve(.underPointer, connected: displays, underPointer: 1) == .output(1))
        #expect(WaylandOverlayOutput.resolve(.native(.x11Crtc(3)), connected: displays) == .any)
    }

    #if os(Linux)
    @Test func reflowUsesTheCompositorWidthUntilTheDockMovesToADifferentOutputOrAxis() {
        let state = LinuxLayerShellPlacementState()
        state.monitorIndex = 0
        let settings = WaylandLayerConfig(spanEdge: true)
        func geometry(_ edge: ScreenEdge) -> LayerShellPlacement.Geometry {
            LayerShellPlacement.computeWith(
                at: .init(size: Vec2(180, 40), edge: edge, margin: 8),
                placement: nil, layer: settings, outputArea: (1440, 900), pointerAnchor: nil)
        }
        state.recordPlace(geometry(.top))
        #expect(state.configuredSpan == nil)
        _ = state.recordConfigure(1210, 40)
        #expect(state.configuredSpan == Vec2(1210, 0))
        state.recordPlace(geometry(.bottom))
        #expect(state.configuredSpan == Vec2(1210, 0))
        state.recordPlace(geometry(.left))
        #expect(state.configuredSpan == nil)
        _ = state.recordConfigure(180, 730)
        #expect(state.configuredSpan == Vec2(0, 730))
        state.monitorIndex = 1
        #expect(state.configuredSpan == nil)
    }
    #endif
}
