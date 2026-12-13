import Foundation
import Testing
@testable import Rune

@Suite("Byte and half-float CPU blend spans")
struct CpuBlendLaneTests {
    private let counts = Array(0...17) + [31, 32, 33, 63, 64, 65, 127, 128, 129]

    private func bytes(_ size: Int, seed: UInt64 = 71) -> [UInt8] {
        var value = seed
        return (0..<size).map { _ in
            value = value &* 6_364_136_223_846_793_005 &+ 1
            return UInt8(truncatingIfNeeded: value >> 32)
        }
    }

    private func check(_ count: Int, _ start: Int, _ draw: (UnsafeMutablePointer<UInt8>) -> Void,
                       _ reference: (UnsafeMutablePointer<UInt8>, Int) -> Void) {
        var actual = bytes(start + count * 4 + 17)
        var expected = actual
        actual.withUnsafeMutableBufferPointer { draw($0.baseAddress! + start) }
        expected.withUnsafeMutableBufferPointer { buffer in
            for i in 0..<count { reference(buffer.baseAddress! + start + 4 * i, i) }
        }
        #expect(actual == expected, "count \(count), first byte \(start)")
    }

    @Test func byteRowsMatchScalarOnUnalignedSubspans() {
        let colors: [SIMD4<Float>] = [
            .zero, SIMD4(1, 0.5, 0.1, 1), SIMD4(0.17, 0.3125, 0.36, 0.48),
            SIMD4(-0.13, 1.2, 0.5 / 255, 0.5), SIMD4(126.5, 127.5, 128.5, 129.5) / 255
        ]
        for n in counts {
            for (index, color) in colors.enumerated() {
                let src = CpuBootBlend.PreSrc(color)
                check(n, index, { dst in
                    CpuBootBlend.overRow(dst, offset: 0, count: n, src: src)
                }, { p, _ in
                    for ch in 0..<4 {
                        p[ch] = CpuBootBlend.quantize(src.c255[ch] + Float(p[ch]) * src.invA)
                    }
                })
            }
        }
    }

    @Test func cachedBytesAndFloatLayerOpacityPreserveStepRounding() {
        for n in counts {
            let pixels = bytes(n * 4 + 1, seed: 986)
            let floats: [SIMD4<Float>] = (0...n).map { i in
                SIMD4(Float(i % 17) / 9, Float(13 - i % 11) / 19, Float(i % 29) / 25, Float(i % 53) / 52)
            }
            for alpha: Float in [0, 0.01, 0.375, 0.5, 0.987, 1] {
                pixels.withUnsafeBufferPointer { buf in
                    let src = buf.baseAddress! + 1
                    check(n, 5, { dst in
                        CpuBootBlend.overBGRA8(dst, src: src, count: n, opacity: alpha, opaque: false)
                    }, { p, i in
                        let j = i * 4
                        let c = SIMD4(Float(src[j + 2]), Float(src[j + 1]), Float(src[j]), Float(src[j + 3]))
                        CpuBootBlend.overRGBA(p, at: 0, c: c * (alpha / 255))
                    })
                }
                check(n, 7, { dst in
                    CpuBootBlend.compositeRowBy(dst, offset: 0, src: floats, count: n, opacity: alpha)
                }, { p, i in CpuBootBlend.overRGBA(p, at: 0, c: floats[i] * alpha) })
            }
        }
    }

    @Test func gammaTablesLcdOrientationAndZeroCoverage() {
        let fill = SIMD4<Float>(0.863, 0.43, 0.37, 0.731)
        for power: Float in [0.65, 1, 1.43, 3.2, 7, 8] {
            let lut = (0...255).map { powf(Float($0) / 255, power) }
            for n in counts {
                var source = bytes(3 * n + 1, seed: 82)
                for i in stride(from: 0, to: n, by: 7) {
                    let j = 1 + i * 3
                    source[j] = i % 2 == 0 ? 0 : (power >= 7 ? 140 : 1)
                    source[j + 1] = 0
                    source[j + 2] = 0
                }
                source.withUnsafeBufferPointer { m in
                    let mask = m.baseAddress! + 1
                    var count: UInt64 = 0
                    check(n, 1, { dst in
                        count = CpuBootBlendLanes.overMask(dst, mask: mask, count: n, fill: fill, lut: lut)
                    }, { p, i in
                        if mask[i] != 0 { CpuBootBlend.overRGBA(p, at: 0, c: fill * lut[Int(mask[i])]) }
                    })
                    #expect(count == UInt64(source[1..<(n + 1)].filter { $0 != 0 }.count))
                    for reverse in [true, false] {
                        var painted: UInt64 = 0
                        check(n, 3, { dst in
                            count = CpuBootBlendLanes.overLCD(dst, mask: mask, count: n, fill: fill,
                                                             lut: lut, bgr: reverse)
                        }, { p, i in
                            let j = i * 3
                            let r = Int(mask[j + (reverse ? 2 : 0)])
                            let g = Int(mask[j + 1])
                            let b = Int(mask[j + (reverse ? 0 : 2)])
                            guard r + g + b != 0 else { return }
                            painted += 1
                            let k = SIMD3(lut[r], lut[g], lut[b])
                            let a = (k.x + k.y + k.z) * (1.0 / 3.0)
                            CpuBootBlend.overLCD(p, at: 0, c: fill * SIMD4(k, a), k: k * fill.w)
                        })
                        #expect(count == painted)
                    }
                }
            }
        }
    }

    @Test func halfRoundingMatchesAllFourScalarConversions() {
        let values: [Float] = [0, -0.0, 1e-8, -3e-6, 6.103_515_6e-5, 0.125, -0.7, 1.8, 1025.5, 65504]
        for rounding in [HalfRounding.nearestEven, .towardZero] {
            for a in values {
                for b in values {
                    let v = SIMD4(a, b, -a, -b)
                    let actual = CpuBootRaster.f16x4(v, rounding)
                    for j in 0..<4 {
                        #expect(actual[j].bitPattern == CpuBootRaster.f16(v[j], rounding).bitPattern)
                    }
                }
            }
        }
    }
}
