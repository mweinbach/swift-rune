import Foundation
import Rune
import RuneKit
import Testing

@MainActor
struct HeadlessScrollBarTests {
    @Test func proportionalThumbAndInverse() {
        let pos = ScrollPos(offset: Vec2(0, 300), max: Vec2(0, 600), viewport: Vec2(80, 200))
        let thumb = thumbAlong(pos, trackLength: 200, minThumb: 24, axis: 1)
        #expect(thumb == ThumbGeometry(offset: 75, length: 50))
        #expect(thumb.travel(200) == 150)
        #expect(offsetAlong(pos, trackLength: 200, thumbOffset: thumb.offset, minThumb: 24, axis: 1) == 300)
        #expect(thumbGeometry(shown: 100, max: 10_000, offset: 10_000, trackLength: 200, minThumb: 30)
                == ThumbGeometry(offset: 170, length: 30))
        #expect(offsetFromThumb(shown: 200, max: 0, currentOffset: 42, trackLength: 200,
                                thumbOffset: 10, minThumb: 24) == 42)
        let pixel = thumbGeometry(shown: 200, max: 1000, offset: 1, trackLength: 200, minThumb: 20, devicePixels: 2)
        #expect(pixel.offset == 0.5 && pixel.length * 2 == (pixel.length * 2).rounded())
        let clamped = thumbGeometry(shown: 100, max: 100, offset: -100, trackLength: 200, minThumb: 10)
        let rubber = ScrollBarMath.thumbAlong(ScrollAxisMetrics(offset: -100, content: 200, viewport: 100),
                                               trackLength: 200, minThumb: 10)
        #expect(clamped.length == 100 && rubber.length == 50)
    }

    @Test func trackPressDistinguishesThumbGrabsFromJumps() {
        #expect(trackLength(viewport: 200, max: 100, top: 20, inset: 4, corner: 12, arrow: 16, minThumb: 24)
                == (128, true))
        #expect(trackLength(viewport: 200, max: 0.4, top: 0, inset: 0, corner: 0, arrow: 0, minThumb: 24)
                == (200, false))
        #expect(trackLength(viewport: 40, max: 100, top: 0, inset: 10, corner: 0, arrow: 0, minThumb: 24)
                == (20, false))
        let thumb = ThumbGeometry(offset: 50, length: 40)
        #expect(classifyTrackPress(50, thumb: thumb, jump: false) { $0 * 3 } == .grabThumb(offset: 150, grab: 0))
        #expect(classifyTrackPress(90, thumb: thumb, jump: true) { $0 * 3 } == .grabThumb(offset: 150, grab: 40))
        #expect(classifyTrackPress(100, thumb: thumb, jump: true) { $0 * 3 } == .jump(offset: 240, grab: 20))
        #expect(classifyTrackPress(49, thumb: thumb, jump: false) { _ in -1 } == .page(toward: -1))
        #expect(classifyTrackPress(91, thumb: thumb, jump: false) { _ in -1 } == .page(toward: 1))
        #expect(steerDrag(shown: 13, to: 50, lastTo: 48, dt: 0.2, max: 500, pitch: 20) == 15)
        #expect(steerDrag(shown: 0, to: 22, lastTo: 0, dt: 0.016, max: 500, pitch: 20) == 25)
        #expect(pageStep(visible: 20, pitch: 25) == nil)
        #expect(pageOffset(current: 40, max: 200, visible: 100, pitch: 20, toward: 1) == 125)
        #expect(pageOffset(current: 40, max: 200, visible: 100, pitch: 20, toward: -1) == 0)
    }

    @Test func orientationRangeAndControls() throws {
        let pos = ScrollPos(offset: Vec2(-1, 150), max: Vec2(120, 600), viewport: Vec2(300, 200))
        #expect(ScrollBarAria.fromScrollPos(pos, .horizontal).valueNow == 0)
        let rt = Runtime(state: (), viewport: Vec2(320, 220)) { _, _ in
            let bar: El<Void> = ScrollBarAria.fromScrollPos(pos, .vertical)
                .controls("content-viewport").label("Document scroll").apply(el().key("sb").size(12, 200))
            return row().child(el().key("content-viewport").size(280, 200)).child(bar)
        }
        _ = rt.frame(at: 0)
        let tree = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON(pretty: false).utf8))
        func find(_ raw: Any) -> [String: Any]? {
            guard let node = raw as? [String: Any] else { return nil }
            if node["key"] as? String == "sb" { return node }
            for child in node["children"] as? [Any] ?? [] {
                if let entry = find(child) { return entry }
            }
            return nil
        }
        let bar = try #require(find(tree))
        #expect(bar["role"] as? String == "scroll-bar")
        #expect(bar["orientation"] as? String == "vertical")
        #expect(bar["name"] as? String == "Document scroll")
        #expect(bar["controls"] as? [String] == ["content-viewport"])
        let range = try #require(bar["range"] as? [Any])
        #expect(range.count == 4 && range[3] is NSNull)
        #expect(range.compactMap { $0 as? Double } == [150, 0, 600])
    }
}
