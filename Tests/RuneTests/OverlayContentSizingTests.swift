// crates/rune/src/overlay/sizing_tests.rs and runtime/frame/hidden.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Measuring and committing content-sized overlays")
struct OverlayContentSizingTests {
    @Test func fittingWidthKeepsHeightAndRebuildsBeforeShowing() {
        let rt = Runtime(state: 3, viewport: Vec2(400, 44), pixelScale: 1) { count, _ in
            var bar: El<Int> = row().gap(4).p(6)
            for index in 0..<count {
                bar = bar.child(el().key("c\(index)").size(50, 20))
            }
            return bar
        }
        rt.nativeOverlay = true
        rt.setOverlaySizing(.init(mode: .fitWidth, minSize: (80, 44), maxSize: (400, 44)),
                            workArea: Vec2(1920, 1080))
        #expect(!rt.buildForShow())
        #expect(rt.measureContentSize(fitWidth: true, fitHeight: false) == Vec2(170, 44))
        #expect(rt.commitCount == 0)
        #expect(rt.takeOverlayFit() == nil)
        _ = rt.renderFrame(at: 0)
        #expect(rt.takeOverlayFit() == Vec2(170, 44))
        #expect(rt.takeOverlayFit() == nil)
        rt.setViewport(Vec2(170, 44))
        rt.update(at: 0.1) { $0 = 4; $1.instant() }
        #expect(rt.buildForShow())
        #expect(rt.takeOverlayFit() == Vec2(224, 44))
        #expect(!rt.buildForShow())
    }

    @Test func maximumWidthWrapsTextAndPreservesOuterMargin() throws {
        let rt = Runtime(state: "Short", viewport: Vec2(400, 200), pixelScale: 1) { string, _ in
            col().p(12).child(col().p(8).child(text(string).wrap(.wrap)))
        }
        rt.nativeOverlay = true
        rt.setOverlaySizing(.init(mode: .fit, maxSize: (180, 260)), workArea: Vec2(1920, 1080))
        let short = rt.measureContentSize(fitWidth: true, fitHeight: true)
        #expect(short.x > 40 && short.x < 180)
        #expect(short.y >= 40)
        rt.update(at: 0) { text, tx in
            text = "This candidate entry is intentionally very long so that it must wrap across several lines inside max_size."
            tx.instant()
        }
        let long = rt.measureContentSize(fitWidth: true, fitHeight: true)
        #expect(long.x <= 180)
        #expect(long.y > short.y + 16 && long.y <= 260)
        _ = rt.renderFrame(at: 0)
        let fit = try #require(rt.takeOverlayFit())
        #expect(fit == long)

        // The cap is temporary. A later short value must be free to shrink.
        rt.setViewport(long)
        rt.update(at: 0.1) { text, tx in
            text = "Short"
            tx.instant()
        }
        #expect(rt.measureContentSize(fitWidth: true, fitHeight: true) == short)
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.takeOverlayFit() == short)
    }

    @Test func zoomAndScreenScaleApplyExactlyOnceWithoutFiringLayoutOnProbe() throws {
        final class Counts { var layouts = 0 }
        let counts = Counts()
        let rt = Runtime(state: counts, viewport: Vec2(240, 144), pixelScale: 2) { _, cx in
            cx.zoom(1.5)
            return col().key("card").p(6).child(el().size(132, 21))
                .onLayout { state, _ in state.layouts += 1 }
        }
        rt.nativeOverlay = true
        rt.setOverlaySizing(.init(mode: .fit, minSize: (40, 20), maxSize: (120, 100)))
        let fit = rt.measureContentSize(fitWidth: true, fitHeight: true)
        #expect(fit == Vec2(120, 49.5))
        #expect(counts.layouts == 0)
        #expect(rt.commitCount == 0)
        #expect(rt.zoom() == 1)
        _ = rt.renderFrame(at: 0)
        #expect(counts.layouts == 1)
        #expect(rt.zoom() == 1.5)
        #expect(rt.takeOverlayFit() == fit)
        rt.setViewport(fit, pixelScale: 1.25)
        _ = rt.renderFrame(at: 0.1)
        let resized = try #require(rt.takeOverlayFit())
        #expect(resized == Vec2(120, 49.6))
        rt.setViewport(resized)
        _ = rt.renderFrame(at: 0.2)
        #expect(rt.takeOverlayFit() == nil)
    }

    @Test func fixedAxisSurvivesFractionalRootAndChangingConstraints() {
        let rt = Runtime(state: (), viewport: Vec2(170, 200), pixelScale: 1) { _, _ in
            col().sizeFull().child(el().size(24, 28))
        }
        rt.nativeOverlay = true
        rt.setOverlaySizing(.init(mode: .fitHeight, minSize: (0, 52), maxSize: (100, 180)))
        #expect(rt.measureContentSize(fitWidth: false, fitHeight: true) == Vec2(170, 52))
        _ = rt.renderFrame(at: 0)
        #expect(rt.takeOverlayFit() == Vec2(170, 52))
        rt.setOverlaySizing(.init(mode: .fitHeight, maxSize: (80, 180)))
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.takeOverlayFit() == Vec2(170, 28))
        rt.setOverlaySizing(.init())
        _ = rt.renderFrame(at: 0.2)
        #expect(!rt.fitWidth && !rt.fitHeight)
        #expect(rt.takeOverlayFit() == nil)
    }
}

extension OverlayContentSizingTests {
    @Test func committedContentKeepsItsEdgeOnTheVirtualDesktop() {
        let spec = OverlaySpec(name: "dynamic-fit", size: Vec2(80, 44), edge: .top,
                               margin: 10, align: .center, makeState: { Float(60) }) { width, _ in
            row().p(4).child(el().size(width, 20))
        }
        let handle = OverlayHandle<Float>(pending: ())
        handle.connect(ConfiguredOverlay(spec: spec).sizing(.fitWidth).maxSize((180, 32)), to: .headlessPool)
        let host = HeadlessOverlay(handle)
        let desktop = VirtualDesktop.single(scale: 2)
        host.prepare(selected: true, area: Vec2(400, 300), wake: Waker {})
        host.resolve(desktop, at: 0, scale: 2)
        #expect(host.frame == [166, 10, 68, 44])
        _ = host.runtime.renderFrame(at: 0)
        _ = host.drain(desktop, at: 0, scale: 2)
        for (i, width) in [Float(116), 220, 40].enumerated() {
            let t = Double(i + 1) * 0.25
            host.runtime.update(at: t) { $0 = width; $1.instant() }
            _ = host.runtime.renderFrame(at: t)
            _ = host.drain(desktop, at: t, scale: 2)
            let expected = min(180, width + 8)
            #expect(host.frame == [200 - expected * 0.5, 10, expected, 44])
            #expect(host.runtime.windowViewport() == Vec2(expected, 44))
            #expect(host.runtime.takeOverlayFit() == nil)
        }
    }
}
