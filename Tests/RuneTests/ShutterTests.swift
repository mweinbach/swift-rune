import Foundation
import Testing
@testable import Rune

@Suite("Headless temporal supersampling", .serialized)
struct ShutterTests {
    @Test func parsingAndValidation() throws {
        #expect(!Shutter().isActive)
        #expect(Shutter.samples(2).isActive)
        #expect(try Shutter.parse("1") == Shutter())
        #expect(try Shutter.parse("8") == Shutter.samples(8))
        #expect(try Shutter.parse("8:360") == Shutter(samples: 8, angle: 360))
        #expect(try Shutter.parse("4:90.5") == Shutter(samples: 4, angle: 90.5))
        #expect(try Shutter.parse("64:360") == Shutter(samples: 64, angle: 360))
        #expect(try Shutter.parse(" 16 : 180 ") == Shutter.samples(16))
        for bad in ["", "0", "65", "99999999999999999999999", "-4", "4.5", "abc",
                    "8:", ":180", "8:0", "8:-90", "8:360.1", "8:nan", "8:inf", "8:180:90"] {
            #expect(throws: ToolingError.self) { try Shutter.parse(bad) }
            #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked(["--snap", "a.png", "--shutter", bad]) }
        }
        let args = try ToolingArgs.parseChecked(["--video", "out.mp4", "--fps", "24", "--shutter", "8:360"])
        #expect(args.shutter == Shutter(samples: 8, angle: 360))
        #expect(try ToolingArgs.parseChecked(["--snap", "out.png", "--shutter", "4"]).shutter == .samples(4))
        for flags in [["--native", "--trace", "t.jsonl"], ["--desktop", "bg.png", "--snap", "out.png"],
                      ["--plan", "plan.json"], ["--inspect-socket", "inspect.sock"]] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked(["--shutter", "4"] + flags) }
        }
        for bad in [Shutter.samples(0), .samples(65), .init(samples: 4, angle: 0),
                    .init(samples: 4, angle: -10), .init(samples: 4, angle: 360.1),
                    .init(samples: 4, angle: .nan), .init(samples: 4, angle: .infinity)] {
            #expect(throws: ToolingError.self) { try HeadlessStepperConfig(shutter: bad).validate() }
        }
    }

    @Test func integrateInLinearLightAndPreserveAlpha() {
        var exposure = ShutterAccumulator()
        exposure.begin(width: 2, height: 1)
        exposure.accumulateRaw([255, 255, 255, 255, 255, 255, 255, 255],
                               format: .rgba8Unorm, premultiplied: true, srgbBlend: true)
        for _ in 0..<7 {
            exposure.accumulateRaw([0, 0, 0, 255, 0, 0, 0, 0], format: .rgba8Unorm, premultiplied: true, srgbBlend: true)
        }
        #expect(exposure.resolveSRGBA8() == [99, 99, 99, 255, 255, 255, 255, 32])
        #expect(exposure.resolveLinearF32(premultiplied: false) == [0.125, 0.125, 0.125, 1, 1, 1, 1, 0.125])
        #expect(exposure.resolveLinearF32(premultiplied: true) == [0.125, 0.125, 0.125, 1, 0.125, 0.125, 0.125, 0.125])
        exposure.begin(width: 1, height: 1)
        exposure.accumulateRaw([255, 0, 0, 128], format: .rgba8Unorm, premultiplied: false, srgbBlend: true)
        exposure.accumulateRaw([0, 0, 255, 128], format: .rgba8Unorm, premultiplied: false, srgbBlend: true)
        #expect(exposure.resolveSRGBA8() == [188, 0, 188, 128])
        exposure.begin(width: 1, height: 1)
        exposure.accumulateRaw([0, 0, 255, 255], format: .bgra8Unorm, premultiplied: true, srgbBlend: true)
        exposure.accumulateRaw([0, 0, 0, 255], format: .bgra8Unorm, premultiplied: true, srgbBlend: true)
        #expect(exposure.resolveSRGBA8() == [188, 0, 0, 255])
        exposure.begin(width: 1, height: 1)
        exposure.accumulateRaw([0, 64, 0, 56, 0, 0, 0, 60], format: .rgba16Float, premultiplied: true, srgbBlend: false)
        exposure.accumulateRaw([0, 0, 0, 0, 0, 0, 0, 60], format: .rgba16Float, premultiplied: true, srgbBlend: false)
        #expect(exposure.resolveLinearF32(premultiplied: false) == [1, 0.25, 0, 1])
        #expect(exposure.resolveSRGBA8() == [255, 137, 0, 255])
        #expect(exposure.resolveTargetBytes(format: .rgba16Float, premultiplied: true, srgbBlend: false)
                == [0, 60, 0, 52, 0, 0, 0, 60])
        #expect(exposure.resolveRGBA64LE(encode: .native).prefix(2) == [255, 255])
        exposure.clear()
        #expect(exposure.resolveSRGBA8() == [0, 0, 0, 0])
    }

    @Test func roundTripAndStorageReuse() {
        var exposure = ShutterAccumulator()
        let row: [UInt8] = (0...255).flatMap { [UInt8($0), UInt8($0), UInt8($0), 255] }
        for count in [1, 2, 8, 16, 64] {
            exposure.begin(width: 256, height: 1)
            for _ in 0..<count { exposure.accumulateRaw(row, format: .rgba8Unorm, premultiplied: true, srgbBlend: true) }
            #expect(exposure.resolveSRGBA8() == row)
        }
        exposure.begin(width: 64, height: 32)
        let capacity = exposure.capacity
        #expect(capacity >= 64 * 32 * 4)
        let frame = [UInt8](repeating: 128, count: 64 * 32 * 4)
        for _ in 0..<50 {
            exposure.begin(width: 64, height: 32)
            exposure.accumulateRaw(frame, format: .rgba8Unorm, premultiplied: true, srgbBlend: true)
            #expect(exposure.capacity == capacity)
        }
    }

    @Test func midpointClockStaysInsideExposureWithoutDrift() {
        let cases: [(Double, Shutter)] = [(30, .init(samples: 8, angle: 360)), (24, .samples(4)),
                                          (60, .init(samples: 16, angle: 90))]
        for (fps, shutter) in cases {
            let dt = shutter.exposureFraction / Double(shutter.samples) / fps
            var previous = 0.0
            for frame in UInt64(0)..<120 {
                let start = Double(frame) / fps, end = Double(frame + 1) / fps
                for sub in 0..<shutter.samples {
                    let instant = shutter.sampleTime(frameIndex: frame, sampleIndex: sub, fps: fps)
                    #expect(instant > previous && instant > start && instant < end)
                    #expect(abs(instant - (start + (Double(sub) + 0.5) * dt)) < 1e-12)
                    if sub > 0 { #expect(abs(instant - previous - dt) < 1e-12) }
                    previous = instant
                }
            }
        }
    }

    private func bar() -> App<Float> {
        App<Float>(size: Vec2(32, 8), state: -1) { x, _ in
            el().sizeFull().bg(.black).child(el().key("bar").absolute(x: x, y: 0).size(1, 8).bg(.white))
        }.poll { x, now, _ in
            let next = Float((now * 240).rounded(.down))
            guard x != next else { return false }
            x = next
            return true
        }.gpuBackend(.software)
    }

    private final class Sink: FrameSink, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [CapturedFrame] = []
        var frames: [CapturedFrame] { lock.withLock { recorded } }
        func frame(_ frame: CapturedFrame) { lock.withLock { recorded.append(frame) } }
    }

    @Test func headlessSinkSeesOneStreakPerNominalFrame() throws {
        func capture(_ flags: [String]) throws -> [CapturedFrame] {
            let sink = Sink()
            let args = try ToolingArgs.parseChecked(["--fps", "30", "--scale", "1", "--frames", "2"] + flags)
            _ = try HeadlessRunner.run(bar().frameSink(sink), args: args)
            return sink.frames
        }
        let blurred = try capture(["--shutter", "8:360"])
        #expect(blurred.map(\.index) == [0, 1])
        for frame in blurred {
            #expect(abs(frame.timeS - Double(frame.index) / 30) < 1e-9)
            for x in 0..<32 {
                let index = (4 * 32 + x) * 4
                let value = frame.rgba[index]
                if x / 8 == frame.index { #expect((97...101).contains(value)) }
                else { #expect(value == 0) }
                #expect(frame.rgba[index + 3] == 255)
            }
        }
        #expect(try capture(["--shutter", "1"]) == capture([]))
    }

    @Test func stepperMovingBarAndHistory() throws {
        for format in [HeadlessPixelFormat.srgbRGBA8, .linearRGBA16F] {
            let config = HeadlessStepperConfig(fps: 30, pixelFormat: format, shutter: .init(samples: 8, angle: 360))
            let stepper = try bar().headlessStepper(config)
            stepper.setRecordHistory(true)
            for index in 0..<2 {
                let (pixels, timing) = try stepper.stepAndReadRGBA()
                let linear = try stepper.readLinearRGBABuffer()
                #expect(timing.frameIndex == UInt64(index) && stepper.frameIndex == timing.frameIndex)
                #expect(timing.timeS == Double(index) / 30 && stepper.timeS == timing.timeS)
                #expect(stepper.timingsHistory.count == index + 1)
                #expect((timing.passes.first?.passCount ?? 0) >= 8)
                #expect(linear.format == format.textureFormat)
                for x in 0..<32 {
                    let pixel = try #require(pixels.pixel(x: x, y: 4))
                    let value = try #require(linear.pixel(x: x, y: 4))
                    if x / 8 == index {
                        #expect((97...101).contains(pixel.x))
                        #expect(abs(value.x - 0.125) < 0.01)
                    } else { #expect(pixel == SIMD4(0, 0, 0, 255)) }
                }
            }
            let seek = try bar().headlessStepper(config)
            try seek.seekToFrame(1)
            #expect(try seek.readRGBABuffer() == stepper.readRGBABuffer())
        }
        let one = try bar().headlessStepper(.init(fps: 30, shutter: .samples(1)))
        let base = try bar().headlessStepper(.init(fps: 30))
        try one.stepFrame()
        try base.stepFrame()
        #expect(try one.readRGBABuffer() == base.readRGBABuffer())
    }
}
