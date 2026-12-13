// SPDX-License-Identifier: MIT
import Testing
import RuneMotion
@testable import Rune

@Suite("Native overlay placement follows fitted content")
@MainActor
struct NativeOverlaySizingTests {
    @Test func backingSizeRoundoffAndOverflowMatchNativeIntegerCasts() {
        let huge = Float.greatestFiniteMagnitude
        #expect(!OverlaySizing.sizeChanged(current: (huge, -huge), next: (huge, -huge), scale: 2))
        #expect(OverlaySizing.sizeChanged(current: (huge, 0), next: (10, 0), scale: huge))
        #expect(!OverlaySizing.sizeChanged(current: (.nan, 0), next: (0, 0), scale: .infinity))
        #expect(OverlaySizing.sizeChanged(current: (0.2499, 0), next: (0.2501, 0), scale: 2))
        #expect(!OverlaySizing.sizeChanged(current: (0.2499, 0), next: (0.2501, 0), scale: 0))
    }

    private func panel(rows: Int, zoom: Float = 1, options: OverlayOptions = .init(contentSizing: .fitHeight))
        -> OverlayHandle<Int> {
        let spec = OverlaySpec(name: "panel", size: Vec2(200, 300), options: options, makeState: { rows }) {
            count, cx in
            cx.zoom(zoom)
            var stack: El<Int> = col().wFull()
            for index in 0..<count {
                stack = stack.child(el().key("row\(index)").size(100, 20).bg(.white))
            }
            return stack
        }
        return OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
    }

    private func geometry<State>(_ handle: OverlayHandle<State>) -> NativeOverlaySizing {
        NativeOverlaySizing(options: handle.options, workArea: Vec2(1920, 1080), scale: 1)
    }

    @Test func openingMeasuresWithoutCommittingAndKeepsHiddenChanges() {
        let handle = panel(rows: 2)
        let geometry = geometry(handle)
        #expect(handle.prepareNativeFit(geometry).size == Vec2(200, 40))
        #expect(handle.runtime.commitCount == 0)
        _ = handle.runtime.frame(at: 0)
        #expect(handle.takeNativeFit() == nil)
        handle.runtime.update(at: 0.1) { $0 = 5; $1.instant() }
        #expect(handle.prepareNativeFit(geometry).size == Vec2(200, 100))
        #expect(handle.runtime.isStale)
        _ = handle.runtime.frame(at: 0.2)
        #expect(handle.takeNativeFit() == nil)
        handle.runtime.update(at: 0.3) { $0 = 4; $1.instant() }
        _ = handle.runtime.frame(at: 0.4)
        #expect(handle.takeNativeFit()?.size == Vec2(200, 80))
        #expect(handle.takeNativeFit() == nil)
        #expect(handle.prepareNativeFit(geometry).size == Vec2(200, 80))
    }

    @Test func clientResizeOnlyChangesUnfittedAxesAndZoomIsAppliedOnce() {
        let handle = panel(rows: 2, zoom: 1.5)
        let geometry = geometry(handle)
        #expect(handle.prepareNativeFit(geometry).size == Vec2(200, 60))
        handle.resize(Vec2(320, 720))
        #expect(handle.size == Vec2(320, 60))
        #expect(handle.prepareNativeFit(geometry).size == Vec2(320, 60))
        _ = handle.runtime.frame(at: 0)
        #expect(handle.takeNativeFit() == nil)
    }

    @Test func rectOriginAndPhysicalCapsStayIndependentOfFittedAxes() {
        let options = OverlayOptions(placement: .rect(.fromXYWH(14, 27, 73, 24)), contentSizing: .fitHeight)
        let fit = NativeOverlaySizing(options: options, workArea: Vec2(400, 300), scale: 1.5, maxPhysDim: 360)
        let resolved = fit.resolved(base: Vec2(100, 100), measured: Vec2(410, 720))
        #expect(resolved == Vec2(73, 240))
        #expect(fit.fittedTarget(size: resolved) == .rect(.fromXYWH(14, 27, 73, 240)))
        let gtk = NativeOverlaySizing(options: options, workArea: Vec2(400, 300), scale: 2, wholePoints: true)
        #expect(gtk.resolved(base: Vec2(100, 100), measured: Vec2(312.5, 44.1)) == Vec2(73, 45))
    }

    @Test func spanningFitsOnlyTheOtherAxisAndKeepsItsClientWidth() {
        var options = OverlayOptions(contentSizing: .fit)
        options.waylandLayer.spanEdge = true
        options.waylandLayer.spanInsets = (10, 16)
        let handle = panel(rows: 3, options: options)
        let bar = NativeOverlaySizing(options: options, workArea: Vec2(1000, 600), scale: 1,
                                      stretched: options.compositorSizedAxes(edge: .top))
        #expect(handle.prepareNativeFit(bar).size == Vec2(974, 60))
        #expect(handle.size == Vec2(200, 60))
        #expect(!handle.runtime.fitWidth && handle.runtime.fitHeight)
        let full = NativeOverlaySizing(options: options, workArea: Vec2(1000, 600), scale: 1, stretched: .both)
        _ = handle.prepareNativeFit(full)
        #expect(!handle.runtime.fitWidth && !handle.runtime.fitHeight)
        #expect(handle.size == Vec2(200, 60))
    }

    @Test func spanningBarWrapsAtTheOutputWidthThenKeepsTheConfiguredExtent() {
        let label = "Status bar segment with enough words to wrap at 120 points but fit at full width"
        let options = OverlayOptions(placement: .edge(.top, margin: 0), contentSizing: .fit)
        let spec = OverlaySpec(name: "status", size: Vec2(120, 32), options: options, makeState: { label }) {
            value, _ in col().wFull().p(8).child(text(value).wrap(.wrap))
        }
        let bar = OverlayHandle(configured: spec.configured(options).spanEdge(true), inCanvas: true)
        let narrow = OverlayHandle(configured: spec.sizing(.fitHeight), inCanvas: true)
        let geometry = NativeOverlaySizing(options: bar.options, workArea: Vec2(1920, 1080), scale: 1,
                                           stretched: .widthAxis)
        let height = narrow.prepareNativeFit(self.geometry(narrow)).size.y
        let initial = bar.prepareNativeFit(geometry)
        #expect(initial.size.x == 1920)
        #expect(initial.size.y < height)
        #expect(bar.size.x == 120)
        #expect(!bar.runtime.fitWidth && bar.runtime.fitHeight)
        let configured = bar.prepareNativeFit(geometry, liveSize: Vec2(1440, initial.size.y))
        #expect(configured.size.x == 1440)
        bar.runtime.requestOverlayFit(width: 640, height: 56)
        #expect(bar.takeNativeFit()?.size == Vec2(1440, 56))
        #expect(bar.size == Vec2(120, 56))
    }

    @Test func spanningDockFitsWidthAndAnEdgeChangeClearsTheOldMeasurement() {
        let options = OverlayOptions(placement: .edge(.left, margin: 0), contentSizing: .fitWidth)
        let spec = OverlaySpec(name: "dock", size: Vec2(40, 120), options: options, makeState: { Float(64) }) {
            width, _ in el().w(width).hFull()
        }
        let dock = OverlayHandle(configured: spec.configured(options).spanEdge(true), inCanvas: true)
        func config(_ stretched: CompositorSizedAxes) -> NativeOverlaySizing {
            NativeOverlaySizing(options: dock.options, workArea: Vec2(1920, 1080), scale: 1, stretched: stretched)
        }
        let side = config(.heightAxis)
        #expect(dock.prepareNativeFit(side).size == Vec2(64, 1080))
        #expect(dock.runtime.fitWidth && !dock.runtime.fitHeight)
        #expect(dock.prepareNativeFit(side, liveSize: Vec2(64, 1044)).size == Vec2(64, 1044))
        dock.runtime.requestOverlayFit(width: 80, height: 300)
        #expect(dock.takeNativeFit()?.size == Vec2(80, 1044))
        #expect(dock.size == Vec2(80, 120))
        dock.runtime.requestOverlayFit(width: 110, height: 300)
        _ = dock.prepareNativeFit(config(.widthAxis))
        #expect(!dock.runtime.fitWidth && !dock.runtime.fitHeight)
        #expect(dock.runtime.overlayLayoutLimits == nil)
        #expect(dock.takeNativeFit() == nil)
        _ = dock.prepareNativeFit(config(.none))
        #expect(dock.runtime.fitWidth && !dock.runtime.fitHeight)
        _ = dock.prepareNativeFit(config(.both))
        #expect(!dock.runtime.fitWidth && !dock.runtime.fitHeight)
    }

    #if os(Linux) || os(Windows)
    @Test func preflightChangesTheSurfaceBeforePaintingAndPollsExactlyOnce() throws {
        let spec = OverlaySpec(name: "live", size: Vec2(100, 100), makeState: { 1 }) { count, _ in
            col().wFull().child(el().size(100, Float(count * 30)).bg(.white))
        }
        let handle = OverlayHandle(configured: spec.sizing(.fitHeight).poll { state, _, tx in
            state += 1
            tx.instant()
            return true
        }, inCanvas: true)
        let surface = handle.prepareNativeFit(geometry(handle)).size
        #expect(surface == Vec2(100, 30))
        let next = try #require(handle.prepareLiveFit(at: 1, viewport: surface, scale: 1))
        #expect(next.size == Vec2(100, 60))
        // GTK resumes the same update after the compositor has configured
        // its target. Do not run the application poll a second time.
        #expect(handle.prepareLiveFit(at: 1.1, viewport: next.size, scale: 1) == nil)
        let cpu = LayeredOverlayPainter(threads: 1)
        let result = try #require(handle.desktopRenderFrame(at: 1.1, viewport: next.size, scale: 1,
                                                           renderer: nil, prewarm: true, layered: cpu))
        #expect(result.frame.width == 100 && result.frame.height == 60)
        #expect(handle.runtime.state == 2)
        #expect(handle.takeNativeFit() == nil)
    }
    #endif
}
