import RuneHeadless
import Testing

struct HeadlessScrollBarImportTests {
    @Test func standaloneThumbGeometryAndSteering() {
        let thumb = thumbGeometry(shown: 200, max: 600, offset: 300, trackLength: 200, minThumb: 24)
        #expect(thumb == ThumbGeometry(offset: 75, length: 50))
        #expect(thumb.travel(200) == 150 && thumb.contains(125))
        #expect(pageStep(visible: 100, pitch: 20) == 85)
        #expect(NUDGE_REST_SECS == 0.1)
        #expect(classifyTrackPress(25, thumb: thumb, jump: false) { $0 } == .page(toward: -1))
        let spec = ScrollBarAria(.horizontal, valueNow: 25, valueMax: 100).controls("strip")
        #expect(spec.valueNow == 25 && spec.controls == "strip")
    }
}
