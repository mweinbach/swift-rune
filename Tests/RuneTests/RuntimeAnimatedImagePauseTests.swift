import Foundation
import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Runtime raster pause forwarding")
struct RuntimeAnimatedImagePauseTests {
    @Test func clockPauseViaTransactionFreezesOnlyImagesAndReanchorsOnResume() throws {
        let pixels = Pixels()
        let frames = [[UInt8](arrayLiteral: 255, 0, 0, 255), [0, 255, 0, 255]].map {
            AnimatedImageFrame(width: 1, height: 1, rgba: Data($0), durationSeconds: 0.125)
        }
        pixels.setDecoded(DecodedImage(id: "paused", width: 1, height: 1, mips: [], frames: frames))
        let runtime = Runtime(state: (), viewport: Vec2(4, 4), pixelScale: 1) { _, _ in
            el().size(4, 4).pixels(pixels)
        }
        func pixel(at time: Double) throws -> SIMD4<UInt8> {
            try RuneRef.render(runtime.frame(at: time)).pixel(x: 2, y: 2)
        }
        #expect(!runtime.animatedImagesPaused)
        #expect(try pixel(at: 0) == SIMD4(255, 0, 0, 255))
        #expect(try pixel(at: 0.125) == SIMD4(0, 255, 0, 255))
        #expect(runtime.nextWakeDeadline(after: 0.125) == 0.25)
        var first = Tx(), pause = Tx()
        first.setAnimatedImagesPaused(false)
        pause.setAnimatedImagesPaused(true)
        first.merge(pause)
        runtime.update(at: 0.125) { _, tx in
            tx.merge(first)
            tx.liveOnly()
        }
        #expect(runtime.animatedImagesPaused)
        #expect(runtime.nextWakeDeadline(after: 0.125) == nil)
        #expect(try pixel(at: 100) == SIMD4(0, 255, 0, 255))
        #expect(runtime.nextWakeDeadline(after: 100) == nil)
        runtime.setAnimatedImagesPaused(false)
        #expect(runtime.nextWakeDeadline(after: 100) == 100)
        #expect(try pixel(at: 101) == SIMD4(0, 255, 0, 255))
        #expect(runtime.nextWakeDeadline(after: 101) == 101.125)
        #expect(try pixel(at: 101.125) == SIMD4(255, 0, 0, 255))
    }
}
