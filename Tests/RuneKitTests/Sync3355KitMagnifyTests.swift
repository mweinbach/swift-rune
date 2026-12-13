import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Ports the 9c5896382 kit cases: `preview_and_stage_accept_phased_pinch_magnify_on_every_platform`
/// (tests/integration/image_zoom.rs) and `canvas_accepts_phased_pinch_magnify_on_every_platform`
/// (tests/integration/zoom_pan.rs). Preview, Stage and Canvas take `onMagnify` on every platform.
@Suite("Sync3355 Kit pinch magnify on every platform")
struct Sync3355KitMagnifyTests {
    private static func approx4(_ a: [Float], _ b: [Float]) -> Bool {
        a.count == 4 && b.count == 4 && (0..<4).allSatisfy { abs(a[$0] - b[$0]) < 1e-2 }
    }

    private static func rectOf<S>(_ rt: Runtime<S>, _ key: String) -> [Float]? {
        rt.elements().first { !$0.exiting && $0.key == key }?.rect
    }

    private static func pinch<S>(_ rt: Runtime<S>, at p: Vec2, _ deltas: [Float], now: Double) {
        rt.magnify(MagnifyEvent(delta: 0, phase: .began), at: p, now: now)
        for d in deltas {
            rt.magnify(MagnifyEvent(delta: d, phase: .changed), at: p, now: now)
        }
        rt.magnify(MagnifyEvent(delta: 0, phase: .ended), at: p, now: now)
    }

    struct PreviewApp { var zoom = ImageZoom() }
    struct StageApp { var zoom = StageZoom() }
    struct CanvasApp { var zoom = ZoomPan() }

    @Test("Preview and Stage zoom on phased pinch magnify")
    func previewAndStageAcceptMagnify() throws {
        let previewRt = Runtime<PreviewApp>(state: PreviewApp(), viewport: Vec2(1000, 700)) { s, _ in
            let preview = Preview<PreviewApp>(
                update: { st, body in body(&st.zoom) },
                natural: Vec2(1600, 1200),
                image: el().key("picture").bg(.white)
            )
            return el().wFull().hFull().child(
                preview.build(s.zoom, kit: Kit.neutral(dark: true), window: Vec2(1000, 700), reducedMotion: true)
            )
        }
        previewRt.frame(at: 0)
        #expect(!previewRt.state.zoom.isZoomed)
        Self.pinch(previewRt, at: Vec2(500, 350), [0.25], now: 0.05)
        previewRt.frame(at: 0.1)
        #expect(previewRt.state.zoom.isZoomed, "Preview must zoom on phased MagnifyEvent")

        let stageRt = Runtime<StageApp>(state: StageApp(), viewport: Vec2(400, 300)) { s, _ in
            el().wFull().hFull().child(
                Stage(update: { st, body in body(&st.zoom) }, natural: Vec2(1600, 1200), image: el().key("stage-picture").bg(.white))
                    .build(s.zoom, kit: Kit.neutral(dark: true), size: Vec2(400, 300))
            )
        }
        stageRt.frame(at: 0)
        #expect(!stageRt.state.zoom.isZoomed)
        Self.pinch(stageRt, at: Vec2(200, 150), [0.5, 2.0 / 1.5 - 1.0], now: 0.05)
        stageRt.frame(at: 0.1)
        #expect(stageRt.state.zoom.isZoomed, "Stage must zoom on phased MagnifyEvent")
        let zoomed = try #require(Self.rectOf(stageRt, "stage-picture"))
        #expect(Self.approx4(zoomed, [-136, -102, 672, 504]), "2x pinched stage rect: \(zoomed)")
    }

    #if !RuneKitCoreOnly || RuneKitZoomPan
    @Test("Canvas zooms on phased pinch magnify")
    func canvasAcceptsMagnify() {
        let rt = Runtime(state: CanvasApp(), viewport: Vec2(400, 300), systemDark: true) { s, _ in
            el().wFull().hFull().child(
                Canvas(\CanvasApp.zoom, contentSize: Vec2(800, 600), content: el().key("content").bg(.white))
                    .minScale(0.25)
                    .label("Diagram")
                    .build(s.zoom, size: Vec2(400, 300))
            )
        }
        rt.frame(at: 0)
        // Hold the view at 1x (fit is 0.5x for 800x600 in 400x300).
        rt.update(at: 0.05) { s, tx in s.zoom.zoomBy(2.0, tx: &tx) }
        rt.frame(at: 0.05)
        #expect(abs(rt.state.zoom.scale - 1.0) < 1e-4)
        Self.pinch(rt, at: Vec2(200, 150), [0.5], now: 0.1)
        rt.frame(at: 0.2)
        #expect(abs(rt.state.zoom.scale - 1.5) < 1e-4, "Canvas must zoom on phased MagnifyEvent: \(rt.state.zoom.scale)")
    }
    #endif
}
