import Foundation
import Testing
@testable import Rune

@Suite("Headless traffic lights")
struct HeadlessChromeTests {
    private let lights: [[Float]] = [[7, 6, 12, 12], [27, 6, 12, 12], [47, 6, 12, 12]]

    @Test func fractionalScaleUsesSameClearancePixelsAtBothDepths() {
        let width = 90, height = 32
        #expect(HeadlessRunner.trafficLightZone(lights.reversed()) == [3, 2, 63, 22])
        for wide in [false, true] {
            let bytes = wide ? 2 : 1
            var pixels = [UInt8](repeating: 0, count: width * height * 4 * bytes)
            HeadlessRunner.paintTrafficLights(&pixels, width: width, height: height,
                                              wide: wide, scale: 1.25, lights: lights)
            func sample(_ x: Int, _ y: Int) -> [Int] {
                (0..<4).map {
                    let offset = ((y * width + x) * 4 + $0) * bytes
                    return wide ? Int(CapturePixels.read16(pixels, offset)) : Int(pixels[offset])
                }
            }
            let unit = wide ? 257 : 1
            #expect(sample(16, 15) == [255, 95, 87, 0].map { $0 * unit })
            #expect(sample(41, 15) == [254, 188, 46, 0].map { $0 * unit })
            #expect(sample(66, 15) == [40, 200, 64, 0].map { $0 * unit })
            for (x, y) in [(3, 10), (78, 10), (29, 2), (29, 27)] {
                #expect(sample(x, y) == [0, 160 * unit, 204 * unit, 0])
            }
            #expect(sample(79, 10) == [0, 0, 0, 0])
            #expect(sample(29, 28) == [0, 0, 0, 0])
        }
    }

    @Test func reportsVisibleControlsAndTotalWithoutCountingBackground() throws {
        let rt = Runtime(state: (), viewport: Vec2(150, 70), pixelScale: 1) { _, _ in
            col().key("background").size(150, 70).bg(.black)
                .child(text("visible").key("title").absolute(x: 8, y: 3))
                .child(text("hidden").key("hidden").absolute(x: 10, y: 2).opacity(0))
                .child(text("far").key("far").absolute(x: 80, y: 20))
        }
        _ = rt.frame(at: 0)
        let pipe = Pipe()
        let overlaps = HeadlessRunner.findTrafficLightOverlaps(runtime: rt, lights: lights,
                                                               standardError: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let report = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(overlaps == ["title"])
        #expect(report.contains("overlaps the traffic lights at"))
        #expect(report.contains("traffic lights at [7.0, 6.0, 12.0, 12.0], 1 overlapping elements"))
    }
}
