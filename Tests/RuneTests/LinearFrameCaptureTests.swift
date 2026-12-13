import Testing
import RuneMotion
@testable import Rune

@Suite("Unclamped linear and sRGB frame readback")
struct LinearFrameCaptureTests {
    private func littleEndian(_ words: [UInt16]) -> [UInt8] {
        words.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] }
    }

    @Test func pixelAccessRespectsBothDimensionsAndTheActualBuffer() {
        let pixels = LinearFramePixels(width: 2, height: 2, scale: 2,
                                       rgba: [SIMD4(1.2, -0.1, 0.2, 1), .zero, SIMD4(1, 2, 3, 0.5)])
        #expect(pixels.pixelColor(0, 0) == Color(r: 1.2, g: -0.1, b: 0.2))
        #expect(pixels.pixel(0, 1) == SIMD4<Float>(1, 2, 3, 0.5))
        #expect(pixels.pixel(1, 1) == nil)
        #expect(pixels.pixel(2, 0) == nil)
        #expect(pixels.pixelColor(0, 2) == nil)
        let huge = LinearFramePixels(width: .max, height: .max, scale: 1, rgba: [.zero])
        #expect(huge.pixel(.max - 1, .max - 1) == nil)
    }

    @Test func wideGamutHighlightAndSubnormalSamplesAreNotClamped() throws {
        let red = Color.p3(1, 0, 0)
        let values: [Float] = [
            red.r, red.g, red.b, 1, red.r * 0.5, red.g * 0.5, red.b * 0.5, 0.5,
            4, 12.5, 100, 1, 2, 6.25, 50, 0.5
        ]
        let raw = littleEndian(values.map(f32ToF16Bits))
        let linear = try FrameCapture.decodeRegionToStraightLinear(
            raw, rowBytes: 32, region: SIMD4(0, 0, 4, 1), format: .rgba16Float).get()
        #expect(linear[0].x > 1.2 && linear[0].y < -0.04 && linear[0].z < -0.015)
        #expect(abs(linear[1].x - red.r) < 0.003)
        #expect(abs(linear[1].y - red.g) < 0.001)
        #expect(abs(linear[1].z - red.b) < 0.001)
        #expect(linear[1].w == 0.5)
        #expect(linear[2] == SIMD4<Float>(4, 12.5, 100, 1))
        #expect(linear[3] == SIMD4<Float>(4, 12.5, 100, 0.5))
        let legacy = try FrameCapture.decodeRegionToStraightRGBA(
            raw, rowBytes: 32, region: SIMD4(0, 0, 1, 1), format: .rgba16Float).get()
        #expect(legacy == [255, 0, 0, 255])

        let one = f32ToF16Bits(1)
        var bits: [UInt16] = [1, 0x8001, 0x03ff, one, 1, 0x8002, 0, 1]
        for bad: UInt16 in [0, 0x8000, 0xb800, 0x8001, 0x7e00, 0x7c00, 0xfc00] {
            bits.append(contentsOf: [one, 0xb400, 0x4800, bad])
        }
        let bytes = littleEndian(bits)
        let edge = try FrameCapture.decodeRegionToStraightLinear(
            bytes, rowBytes: bytes.count, region: SIMD4(0, 0, 9, 1), format: .rgba16Float).get()
        let subnormal: Float = 1 / 16_777_216
        #expect(edge[0] == SIMD4(subnormal, -subnormal, 1023 * subnormal, 1))
        #expect(edge[1] == SIMD4(1, -2, 0, subnormal))
        #expect(edge.dropFirst(2).allSatisfy { $0 == .zero })
    }

    @Test func gammaBlendedHalfFloatIsDecodedExactlyOnce() throws {
        let raw = littleEndian([0.25, 0.125, 0.5, 0.5, 1.2, -0.1, 0.02, 1].map(f32ToF16Bits))
        let preview = try FrameCapture.decodeRegionToStraightRGBA(
            raw, rowBytes: 16, region: SIMD4(0, 0, 1, 1), format: .rgba16Float, srgbBlend: true).get()
        #expect(preview == [128, 64, 255, 128])
        let linear = try FrameCapture.decodeRegionToStraightLinear(
            raw, rowBytes: 16, region: SIMD4(0, 0, 2, 1), format: .rgba16Float, srgbBlend: true).get()
        #expect(abs(linear[0].x - Color.extendedSrgbDecode(0.5)) < 0.00001)
        #expect(linear[1].x > 1.5 && linear[1].y < -0.01)
        let nan = littleEndian([0x7e00, 0x7c00, 0xfc00, 0x3c00])
        let clipped = try FrameCapture.decodeRegionToStraightRGBA(
            nan, rowBytes: 8, region: SIMD4(0, 0, 1, 1), format: .rgba16Float).get()
        #expect(clipped == [0, 255, 0, 255])
    }

    @Test func rowPitchSwizzleHardwareSrgbAndTenBitPrecision() throws {
        var bgra = [UInt8](repeating: 55, count: 32)
        bgra[0..<8] = [0, 0, 255, 255, 0, 64, 0, 128]
        bgra[16..<24] = [99, 88, 77, 0, 128, 128, 128, 255]
        let pixels = try FrameCapture.decodeRegionToStraightLinear(
            bgra, rowBytes: 16, region: SIMD4(0, 0, 2, 2), format: .bgra8Unorm).get()
        #expect(pixels[0] == SIMD4<Float>(1, 0, 0, 1))
        #expect(abs(pixels[1].y - Color.extendedSrgbDecode(0.5)) < 0.000001)
        #expect(abs(pixels[1].w - 128.0 / 255) < 0.000001)
        #expect(pixels[2] == .zero)
        #expect(abs(pixels[3].z - Color.extendedSrgbDecode(128.0 / 255)) < 0.000001)

        let hardware = try FrameCapture.decodeRegionToStraightLinear(
            [0, 0, 137, 128, 0, 0, 255, 200], rowBytes: 8,
            region: SIMD4(0, 0, 2, 1), format: .bgra8UnormSrgb).get()
        #expect(abs(hardware[0].x - 0.5) < 0.01)
        #expect(hardware[1].x == 1)
        let packed = try FrameCapture.decodeRegionToStraightLinear(
            [255, 3, 0, 224, 255, 3, 0, 0], rowBytes: 8,
            region: SIMD4(0, 0, 2, 1), format: .rgb10a2Unorm).get()
        #expect(packed[0].x == 1 && packed[0].y == 0 && packed[0].w == 1)
        #expect(abs(packed[0].z - Color.extendedSrgbDecode(512.0 / 1023)) < 0.000001)
        #expect(packed[1] == .zero)
    }

    @Test func outOfRangeReadsAreRejectedBeforeAllocation() throws {
        #expect(CaptureFormat(textureFormat: .depth24Plus) == nil)
        let one = [UInt8](repeating: 0, count: 8)
        let bad: [(SIMD4<UInt32>, Int)] = [
            (SIMD4(0, 0, 0, 1), 8), (SIMD4(0, 0, 1, 1), -1),
            (SIMD4(0, 0, .max, .max), 8), (SIMD4(0, 0, .max, 1), 8),
            (SIMD4(1, 1, 1, 1), Int.max), (SIMD4(0, .max, 1, .max), 8),
            (SIMD4(0, 0, 1, .max), 0), (SIMD4(1, 0, 1, 1), 8)
        ]
        for (region, row) in bad {
            let small = FrameCapture.decodeRegionToStraightRGBA(one, rowBytes: row, region: region, format: .rgba16Float)
            let wide = FrameCapture.decodeRegionToStraightLinear(one, rowBytes: row, region: region, format: .rgba16Float)
            #expect((try? small.get()) == nil)
            #expect((try? wide.get()) == nil)
        }
        let rect = try FrameCapture.cropRect(SIMD4(0, 0, .greatestFiniteMagnitude, .greatestFiniteMagnitude),
                                             scale: 8, size: (.max, .max)).get()
        #expect(rect == SIMD4(0, 0, UInt32.max, UInt32.max))
    }

    struct State {
        var hidden = false
        var sequence: [Int] = []
        var linear: [Result<LinearFramePixels, CaptureError>] = []
        var bytes: [Result<FramePixels, CaptureError>] = []
    }

    private func request(_ tx: inout Tx) {
        tx.captureFrameLinear { (state: inout State, result, _) in
            state.sequence.append(1)
            state.linear.append(result)
        }
        tx.captureFrameRect(x: 4, y: 0, width: 4, height: 8) { (state: inout State, result, _) in
            state.sequence.append(2)
            state.bytes.append(result)
        }
        tx.captureFrameRectLinear(SIMD4(0, 0, 4, 8)) { (state: inout State, result, _) in
            state.sequence.append(3)
            state.linear.append(result)
        }
        tx.captureFrameRectLinear(x: 10, y: 0, width: 4, height: 8) { (state: inout State, result, _) in
            state.sequence.append(4)
            state.linear.append(result)
        }
    }

    @Test func mixedQueueCropsAfterTheSameTransactionAndCancelsInFlightOnce() throws {
        let rt = Runtime(state: State(), viewport: Vec2(8, 8), pixelScale: 2) { state, _ in
            var root: El<State> = el().sizeFull().bg(Color(r: 1, g: 0, b: 0))
            root = root.child(el().absolute(x: 4, y: 0).size(4, 8).bg(Color(r: 0, g: 0, b: 1)))
            if !state.hidden { root = root.child(el().absolute(x: 0, y: 0).size(8, 8).bg(.white)) }
            return root
        }
        rt.renderFrame(at: 0)
        rt.update { state, tx in
            tx.instant()
            state.hidden = true
            request(&tx)
        }
        rt.renderFrame(at: 1)
        #expect(rt.state.sequence.isEmpty)
        rt.renderFrame(at: 2)
        #expect(rt.state.sequence == [1, 2, 3, 4])
        let full = try rt.state.linear[0].get()
        let crop = try rt.state.linear[1].get()
        let bytes = try rt.state.bytes[0].get()
        #expect(full.width == 16 && full.height == 16 && full.scale == 2)
        #expect(full.pixel(2, 2) == SIMD4<Float>(1, 0, 0, 1))
        #expect(full.pixel(13, 2) == SIMD4<Float>(0, 0, 1, 1))
        #expect(crop.width == 8 && crop.height == 16 && crop.rgba.allSatisfy { $0.x == 1 })
        #expect(bytes.width == 8 && bytes.height == 16 && bytes.rgba.prefix(4) == [0, 0, 255, 255])
        #expect(rt.state.linear[2] == .failure(.emptyRect))
        rt.update { _, tx in request(&tx) }
        let reads = rt.takeFrameCaptures()
        #expect(reads.map(\.kind) == [.linearF32, .srgb8, .linearF32, .linearF32])
        rt.answerFrameCapture(id: reads[0].id, result: .success(bytes))
        rt.cancelFrameCaptures(.windowClosed)
        #expect(rt.state.linear[3] == .failure(.failed("capture format mismatch")))
        #expect(rt.state.linear[4] == .failure(.windowClosed))
        #expect(rt.state.bytes[1] == .failure(.windowClosed))
        rt.answerLinearFrameCapture(id: reads[3].id, result: .success(crop))
        rt.renderFrame(at: 3)
        #expect(rt.state.sequence == [1, 2, 3, 4, 1, 2, 3, 4])
    }

    private func checkStepper(_ stepper: HeadlessStepper<State>) throws {
        stepper.update { _, tx in request(&tx) }
        _ = try stepper.stepFrame()
        #expect(stepper.state.sequence.isEmpty)
        _ = try stepper.stepFrame()
        #expect(stepper.state.sequence == [1, 2, 3, 4])
        let full = try stepper.state.linear[0].get()
        let crop = try stepper.state.linear[1].get()
        #expect(crop.width == 4)
        let wide = try #require(full.pixelColor(2, 2))
        #expect(wide.r > 1.1 && wide.g < -0.02 && wide.b < 0)
        #expect(crop.pixelColor(2, 2) == wide)
        let bytes = try stepper.state.bytes[0].get()
        #expect(Array(bytes.rgba.prefix(4)) == [255, 0, 0, 255])
        #expect(stepper.state.linear[2] == .failure(.emptyRect))
    }

    @Test func headlessReferenceReadsTheLinearTarget() throws {
        let app = App<State>(size: Vec2(8, 8), state: State()) { _, _ in
            el().sizeFull().bg(.p3(1, 0, 0))
        }.gpuBackend(.software)
        try checkStepper(app.headlessStepper(.init(pixelFormat: .linearRGBA16F, settlePasses: 0)))
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test @MainActor func headlessGPUReadsTheLinearTarget() throws {
        let app = App<State>(size: Vec2(8, 8), state: State()) { _, _ in
            el().sizeFull().bg(.p3(1, 0, 0))
        }
        try checkStepper(HeadlessStepper(app, config: .init(pixelFormat: .linearRGBA16F, settlePasses: 0),
                                         renderer: OffscreenGPURenderer()))
    }
    #endif
}
