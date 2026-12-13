import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Virtual desktop window blend spaces", .serialized)
struct VirtualDesktopBlendTests {
    @Test func fractionalOriginsSampleAtDestinationPixelCenters() {
        let colors: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255]
        func pixels(_ origin: Float) -> [UInt8] {
            DesktopComposite.compositeFrame(
                backdropRGBA: [], width: 4, height: 1, scale: 1,
                windows: [(colors, 3, 1, (origin, 0), 0, false, false)],
                srgbBlend: [true]
            ).rgba
        }
        let quarter = pixels(0.25)
        #expect(Array(quarter[4..<8]) == [0, 255, 0, 255])
        #expect(Array(quarter[12..<16]) == [0, 0, 0, 255])
        let shifted = pixels(0.75)
        #expect(Array(shifted[0..<4]) == [0, 0, 0, 255])
        #expect(Array(shifted[8..<12]) == [0, 255, 0, 255])
        #expect(Array(pixels(-0.75)[0..<4]) == [0, 255, 0, 255])
    }

    private func spec(
        _ key: String, _ rgb: SIMD3<UInt8>, _ alpha: Float, _ srgb: Bool,
        x: Int32 = 4, y: Int32 = 4, side: UInt32 = 24
    ) -> AppWindowSpec<Void> {
        let color = Color(
            r: FrameCapture.srgbDecode(Float(rgb.x) / 255),
            g: FrameCapture.srgbDecode(Float(rgb.y) / 255),
            b: FrameCapture.srgbDecode(Float(rgb.z) / 255), a: alpha
        )
        let app = App<Void>(title: key, size: Vec2(1, 1), state: ()) { _, _ in
            el().sizeFull().bg(color)
        }.srgbBlend(srgb).windowOptions(WindowOptions(
            transparent: true, hasShadow: false, borderless: true, position: (x, y), physicalSize: (side, side)
        ))
        return .fromApp(key, app)
    }

    @Test func blendModeIsLiveThroughMemberAndTransaction() {
        let host = DesktopWindow(key: "white", spec: spec("white", .init(repeating: 255), 0.5, true), scale: 1)
        let member: any DesktopMember = host
        let display = VirtualDesktop.single(scale: 1)
        host.start(desktop: display)
        #expect(member.srgbBlend)
        for mode in [false, true] {
            host.runtime.update { _, tx in tx.setSrgbBlend(mode) }
            _ = host.drain(desktop: display, t: 0)
            host.advance(dt: 1 / 60)
            #expect(member.srgbBlend == mode)
        }
        let linear = DesktopWindow(key: "linear", spec: spec("linear", .zero, 1, false), scale: 1)
        #expect(!linear.srgbBlend)
    }

    @Test(arguments: [false, true])
    func eachWindowBlendsInItsOwnSpace(gpu: Bool) throws {
        if gpu && (try? OffscreenGPURenderer()) == nil { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-desktop-blend-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func composite(_ background: SIMD3<UInt8>, _ windows: [AppWindowSpec<Void>]) throws -> Frame {
            let backdrop = dir.appendingPathComponent("background.png")
            let snap = dir.appendingPathComponent("snap.png")
            let bytes = [background.x, background.y, background.z, 255]
            try Frame(width: 96, height: 64, rgba: Array(repeating: bytes, count: 96 * 64).flatMap { $0 })
                .writePNG(to: backdrop)
            var args = try ToolingArgs.parseChecked(["--desktop", backdrop.path, "--scale", "1", "--snap", snap.path])
            args.requireGPU = gpu
            args.forceCPU = !gpu
            try RuneMultiWindow.runHeadless(windows.map { $0.boxed() }, args: args)
            return try Frame.fromPNG(data: Data(contentsOf: snap))
        }

        func check(_ frame: Frame, _ x: Int, _ y: Int, _ expected: SIMD4<UInt8>) {
            let pixel = frame.pixel(x: x, y: y)
            for i in 0..<4 {
                #expect(abs(Int(pixel[i]) - Int(expected[i])) <= 1,
                        "(\(x),\(y)) got \(pixel), expected \(expected), gpu \(gpu)")
            }
        }
        let paper = SIMD3<UInt8>(repeating: 243)
        let veil = try composite(paper, [spec("veil", paper, 0.46, true, x: 16, y: 16, side: 32)])
        #expect(veil.pixel(x: 4, y: 4) == SIMD4(243, 243, 243, 255))
        for (x, y) in [(16, 16), (34, 36), (47, 47)] { check(veil, x, y, SIMD4(243, 243, 243, 255)) }

        let white = SIMD3<UInt8>(repeating: 255)
        let black = try composite(.zero, [spec("s", white, 0.5, true), spec("l", white, 0.5, false, x: 36)])
        check(black, 16, 16, SIMD4(128, 128, 128, 255))
        check(black, 48, 16, SIMD4(188, 188, 188, 255))

        let src = SIMD3<UInt8>(220, 140, 80)
        let mixed = try composite(SIMD3(60, 120, 200), [
            spec("s", src, 0.4, true), spec("l", src, 0.4, false, x: 36),
            spec("opaque", src, 1, true, x: 68),
        ])
        check(mixed, 16, 16, SIMD4(124, 128, 152, 255))
        check(mixed, 48, 16, SIMD4(152, 128, 165, 255))
        check(mixed, 80, 16, SIMD4(220, 140, 80, 255))

        let overlap = try composite(.zero, [
            spec("base", paper, 1, true, x: 8, y: 8, side: 48),
            spec("top", paper, 0.46, true, x: 16, y: 16, side: 32),
        ])
        check(overlap, 12, 12, SIMD4(243, 243, 243, 255))
        check(overlap, 32, 32, SIMD4(243, 243, 243, 255))
    }
}
