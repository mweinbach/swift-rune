import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Integer linear-light mip reduction")
struct LinearMipPrecisionTests {
    @Test func allLinearCodesMatchTheForwardCurveAndRespectAlpha() {
        let table = LinearMipGenerator.linear16
        for linear in 0...65_535 {
            let expected = UInt8((MotionColor.srgbEncode(Float(linear) / 65_535) * 255).rounded())
            guard table.encode(linear, alpha: 255) == expected, table.encode(linear, alpha: 0) == 0 else {
                Issue.record("Wrong sRGB encoding or zero-alpha cap at linear code \(linear)")
                return
            }
        }
        for byte in 0...255 {
            #expect(table.encode(table.decode[byte], alpha: 255) == UInt8(byte))
            #expect(table.encode(65_535, alpha: byte) == table.encode(byte * 257, alpha: 255))
        }
    }

    @Test func premultiplicationAndBoxHalvingRoundOnce() throws {
        let gray = Data([54, 55, 95, 96, 121, 122, 253, 254] as [UInt8])
        let pixels = Data(gray.flatMap { [$0, $0, $0, 1] })
        let mip = try #require(LinearMipGenerator.generateChain(width: 8, height: 1, straightRGBA: pixels).first)
        #expect(stride(from: 0, to: pixels.count, by: 4).map { mip.rgba[$0] } == [0, 1, 1, 2, 2, 3, 12, 13])

        func reduced(_ pixels: [UInt8]) -> Data? {
            LinearMipGenerator.generateChain(width: 2, height: 2, straightRGBA: Data(pixels)).last?.rgba
        }
        let clear: [UInt8] = [0, 255, 0, 0]
        let black: [UInt8] = [0, 0, 0, 255]
        let white: [UInt8] = [255, 255, 255, 255]
        #expect(reduced(black + white + white + black) == Data([188, 188, 188, 255]))
        #expect(reduced([255, 0, 0, 255] + clear + clear + clear) == Data([137, 0, 0, 64]))
        #expect(reduced([255, 255, 255, 1] + clear + clear + clear) == Data(count: 4))
    }

    @Test func mixedOpacityExactBytesSurviveOddEdgesAndSlicedReduction() throws {
        let colors: [[UInt8]] = [[240, 60, 20, 255], [20, 180, 250, 128], [255, 255, 255, 2], [0, 255, 0, 0]]
        for size: UInt32 in [4, 5] {
            var bytes = Data()
            for y in 0..<size {
                for x in 0..<size { bytes.append(contentsOf: colors[(x < 2 ? 0 : 1) + (y < 2 ? 0 : 2)]) }
            }
            let first: [UInt8] = size == 4
                ? [240, 60, 20, 255, 12, 132, 184, 128, 22, 22, 22, 2, 0, 0, 0, 0]
                : [197, 73, 81, 184, 9, 119, 167, 102, 18, 18, 18, 2, 0, 0, 0, 0]
            let last: [UInt8] = size == 4 ? [129, 75, 99, 96] : [105, 72, 97, 72]
            let levels = LinearMipGenerator.generateChain(width: size, height: size, straightRGBA: bytes)
            try #require(levels.count == 3)
            #expect(levels[1].rgba.elementsEqual(first))
            #expect(levels[2].rgba.elementsEqual(last))
            let stepper = try #require(MipStepper(width: size, height: size, straightRGBA: bytes))
            while !stepper.step(budgetPixels: 1) {}
            #expect(stepper.mips == levels)
        }
    }
}
