import Foundation
import Testing
@testable import Rune

@Suite("Color grading LUT parsing and interpolation")
struct GradeLUTTests {
    private func cube(size: UInt32, header: String = "", map: (SIMD3<Float>) -> SIMD3<Float> = { $0 }) throws -> String {
        let rows = try LUT3D.identity(size: size).data
        let text = rows.map { value -> String in
            let rgb = map(value)
            return "\(rgb.x) \(rgb.y) \(rgb.z)"
        }.joined(separator: "\r\n")
        return "\(header)\r\nLUT_3D_SIZE \(size) # red-fastest\r\n\(text)\r\n"
    }

    @Test func headersCommentsAndDomain() throws {
        let header = """
          # exported preset
          TITLE "Warm #1 Grade"
          DOMAIN_MIN -0.1 0 0.2
          DOMAIN_MAX 1.1 1 1.2
        """
        let lut = try LUT3D.parseCube(cube(size: 3, header: header))
        #expect(lut.title == "Warm #1 Grade")
        #expect(lut.size == 3 && lut.data.count == 27)
        #expect(lut.domainMin == [-0.1, 0, 0.2] && lut.domainMax == [1.1, 1, 1.2])
        let ranged = try LUT3D.parseCube(cube(size: 2, header: "LUT_3D_INPUT_RANGE 0.2 0.6"))
        #expect(ranged.domainMin == SIMD3(repeating: 0.2))
        #expect(ranged.domainMax == SIMD3(repeating: 0.6))
        let mid = ranged.sampleTetrahedral([0.4, 0.3, 0.5])
        #expect(abs(mid.x - 0.5) < 1e-5 && abs(mid.y - 0.25) < 1e-5 && abs(mid.z - 0.75) < 1e-5)
    }

    @Test func invalidHeadersAndSizes() throws {
        let cases: [(String, LUTError)] = [
            ("# empty\n", .missingSize),
            ("LUT_1D_SIZE 32\n0 0 0", .unsupported1DLUT),
            ("LUT_1D_INPUT_RANGE 0 1", .unsupported1DLUT),
            ("LUT_3D_SIZE 1", .invalidSize(1)),
            ("LUT_3D_SIZE 66", .invalidSize(66)),
            ("LUT_3D_SIZE 2\nLUT_3D_SIZE 3", .duplicateSize),
            ("LUT_3D_SIZE 2\nDOMAIN_MIN 1 0 0\nDOMAIN_MAX 1 1 1", .invalidDomain),
            ("LUT_3D_INPUT_RANGE -inf 2", .invalidDomain),
            ("LUT_3D_SIZE 2\n0 0 0\n1 0 0", .entryCountMismatch(expected: 8, actual: 2)),
            ("LUT_3D_SIZE 2\nNaN 0 0", .nonFiniteValue(line: 2)),
            ("LUT_3D_SIZE 2\n0 1", .malformedLine(line: 2)),
            ("LUT_3D_SIZE 2 2", .malformedLine(line: 1)),
            ("# empty\n\nLUT_3D_SIZE_A 2", .malformedLine(line: 3)),
        ]
        for (text, expected) in cases {
            #expect(throws: expected) { try LUT3D.parseCube(text) }
        }
        #expect(throws: LUTError.invalidSize(0)) { try LUT3D.identity(size: 0) }
        #expect(throws: LUTError.invalidSize(.max)) { try LUT3D.identity(size: .max) }
        #expect(throws: LUTError.nonFiniteValue(line: 1)) {
            try LUT3D(size: 2, data: Array(repeating: [0, 0, .infinity], count: 8))
        }
        #expect(MAX_CUBE_BYTES == 32 * 1024 * 1024)
        let large = String(repeating: " ", count: MAX_CUBE_BYTES + 1)
        #expect(throws: LUTError.inputTooLarge(bytes: MAX_CUBE_BYTES + 1, limit: MAX_CUBE_BYTES)) {
            try LUT3D.parseCube(large)
        }
    }

    @Test func identityAndClampedEndpoints() throws {
        let lut = try LUT3D.identity(size: 17)
        let values: [SIMD3<Float>] = [.zero, .one, [0.5, 0.25, 0.75], [-1, 0.2, 1.8], [0.37, 0.51, 0.01]]
        for rgb in values {
            for mode in [LUTInterpolation.trilinear, .tetrahedral] {
                let actual = lut.sample(rgb, mode: mode)
                for i in 0..<3 { #expect(abs(actual[i] - min(1, max(0, rgb[i]))) < 1e-5) }
            }
        }
    }

    @Test func allSixTetrahedra() throws {
        func affine(_ a: SIMD3<Float>) -> SIMD3<Float> {
            let r = 0.05 + 0.7 * a.x + 0.2 * a.y - 0.1 * a.z
            let g = 0.02 - 0.05 * a.x + 0.85 * a.y + 0.15 * a.z
            let b = 0.08 + 0.1 * a.x - 0.15 * a.y + 0.9 * a.z
            return [r, g, b]
        }
        let lut = try LUT3D.parseCube(cube(size: 5, map: affine))
        let probes: [SIMD3<Float>] = [[0.2, 0.1, 0.05], [0.2, 0.05, 0.1], [0.1, 0.2, 0.05],
                                        [0.05, 0.2, 0.1], [0.1, 0.05, 0.2], [0.05, 0.1, 0.2]]
        for p in probes {
            let expected = affine(p)
            for mode in [LUTInterpolation.trilinear, .tetrahedral] {
                let value = lut.sample(p, mode: mode)
                for i in 0..<3 { #expect(abs(value[i] - expected[i]) < 1e-5) }
            }
        }
        var data = Array(repeating: SIMD3<Float>.zero, count: 8)
        data[7] = .one
        let nonlinear = try LUT3D(size: 2, data: data)
        #expect(nonlinear.sampleTrilinear([0.5, 0.5, 0.5]).x == 0.125)
        #expect(nonlinear.sampleTetrahedral([0.5, 0.5, 0.5]).x == 0.5)
    }

    @Test func hashExcludesTitleCanonicalizesZeroAndIncludesDomain() throws {
        let base = try LUT3D.identity(size: 2)
        #expect(base.contentHash == 0x7317_bce3_ef33_8506)
        let tagged = try LUT3D.parseCube(cube(size: 2, header: "TITLE Other"))
        #expect(tagged.contentHash == base.contentHash)
        var data = base.data
        data[0].x = -Float.zero
        #expect(try LUT3D(size: 2, data: data).contentHash == base.contentHash)
        #expect(try LUT3D(size: 2, domainMin: [-1, 0, 0], data: data).contentHash != base.contentHash)
        data[0].x = 0.01
        #expect(try LUT3D(size: 2, data: data).contentHash != base.contentHash)
    }

    @Test func boundedHalfFloatAndNormalizedPacking() throws {
        var data = try LUT3D.identity(size: 2).data
        data[0] = [100_000, -100_000, 65_520]
        data[1] = [-65_520, 65_504, -65_504]
        data[2] = [0.5, 1 / 65_536, -0.0]
        let lut = try LUT3D(size: 2, data: data)
        let half = lut.packRGBA16F(), bytes = lut.packRGBA8Unorm()
        #expect(half.count == 64 && bytes.count == 32)
        func value(_ channel: Int) -> Float {
            f16BitsToF32(UInt16(half[channel * 2]) | UInt16(half[channel * 2 + 1]) << 8)
        }
        #expect(value(0) == 65_504 && value(1) == -65_504 && value(2) == 65_504 && value(3) == 1)
        #expect(value(4) == -65_504 && value(5) == 65_504 && value(6) == -65_504)
        #expect(value(9) == 1 / 65_536 && value(10).sign == .minus)
        #expect(Array(bytes.prefix(12)) == [255, 0, 255, 255, 0, 255, 0, 255, 128, 0, 0, 255])
        #expect((0..<32).allSatisfy { value($0).isFinite })
    }
}
