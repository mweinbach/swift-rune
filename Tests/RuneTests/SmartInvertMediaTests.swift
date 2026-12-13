import Testing
@testable import Rune

@Suite("Smart Invert exemptions in native and raster frames")
@MainActor
struct SmartInvertMediaTests {
    private let coral: [UInt8] = [204, 51, 102, 255]
    private let inverse: [UInt8] = [51, 204, 153, 255]

    private func bitmap(_ color: [UInt8]) -> Pixels {
        let image = Pixels()
        image.set(width: 8, height: 8, rgba: Array(repeating: color, count: 64).flatMap { $0 })
        return image
    }

    private func images(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_IMAGE }
    }

    private func flags(_ frame: RenderFrame) -> [Bool] {
        images(frame).map { (UInt32(max(0, $0.params.z).rounded()) & IMAGE_FLAG_INVERT) != 0 }
    }

    private func paint(_ frame: RenderFrame, width: Int, height: Int) throws -> (Int, Int) -> [UInt8] {
        var target = CpuBootTarget(width: width, height: height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        let bytes = target.pixels
        let stride = target.stride
        return { x, y in
            let i = y * stride + x * 4
            return [bytes[i + 2], bytes[i + 1], bytes[i], bytes[i + 3]]
        }
    }

    private func near(_ actual: [UInt8], _ expected: [UInt8]) -> Bool {
        zip(actual, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 }
    }

    @Test func untintedPhotosOnlyAndInheritedExemptionIsAppliedOnce() throws {
        let photo = bitmap(coral)
        let mask = bitmap([255, 255, 255, 255])
        let tint = try #require(Color.hex("#cc3366"))
        let first = NativeView(), second = NativeView()
        let rt = Runtime(state: (), viewport: Vec2(40, 200), pixelScale: 1) { _, _ in
            let artwork: El<Void> = col().size(40, 60).ignoresInvertColors(true)
                .child(el().size(40, 20).bg(tint))
                .child(el().size(40, 20).bg(tint).ignoresInvertColors(true))
                .child(el().size(40, 20).bg(tint).ignoresInvertColors(false))
            return col().sizeFull()
                .child(el().size(40, 20).pixels(photo))
                .child(el().size(40, 20).pixels(photo).ignoresInvertColors(false))
                .child(el().size(40, 20).pixels(mask).pixelsTint(tint))
                .child(artwork)
                .child(el().size(40, 20).nativeView(first))
                .child(el().size(40, 20).nativeView(second).ignoresInvertColors(false))
        }
        rt.setSrgbBlend(true)
        let before = rt.renderFrame(at: 0)
        #expect(rt.nativeViews().map(\.ignoresInvertColors) == [true, false])
        #expect(flags(before) == [false, false, false])
        let original = try paint(before, width: 40, height: 200)
        #expect(original(20, 10) == coral)
        #expect(original(20, 30) == coral)
        rt.setInvertColors(true)
        let on = rt.renderFrame(at: 1 / 60)
        #expect(flags(on) == [true, false, false])
        let rgba = try paint(on, width: 40, height: 200)
        #expect(near(rgba(20, 10), inverse))
        #expect(rgba(20, 30) == coral)
        #expect(near(rgba(20, 70), inverse))
        #expect(rgba(20, 90) == rgba(20, 70))
        #expect(near(rgba(20, 110), coral))
        rt.setInvertColors(false)
        let after = rt.renderFrame(at: 2 / 60)
        #expect(flags(after) == flags(before))
        let restored = try paint(after, width: 40, height: 200)
        #expect(restored(20, 10) == coral)
    }

    @Test func inlineAndPillImagesCarryIndependentExemption() throws {
        let photo = bitmap(coral)
        let rt = Runtime(state: (), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            let label: El<Void> = text("logo @img").size(200, 30)
            let inline = label.inlineImage(5..<9, .init(pixels: photo, width: 16, ascent: 16, descent: 0))
            let pill = label.pillWithImage(5..<9, .default, photo)
            return col().sizeFull()
                .child(inline.key("inline"))
                .child(inline.key("inline-opt").ignoresInvertColors(false))
                .child(pill.key("pill"))
                .child(pill.key("pill-opt").ignoresInvertColors(false))
        }
        rt.setSrgbBlend(true)
        let before = rt.renderFrame(at: 0)
        #expect(flags(before) == [false, false, false, false])
        rt.setInvertColors(true)
        let on = rt.renderFrame(at: 1 / 60)
        #expect(flags(on) == [true, false, true, false])
        let rgba = try paint(on, width: 200, height: 120)
        for (index, image) in images(on).enumerated() {
            let r = image.rect
            let center = rgba(Int(r.x + r.z / 2), Int(r.y + r.w / 2))
            #expect(near(center, index.isMultiple(of: 2) ? inverse : coral))
        }
        rt.setInvertColors(false)
        #expect(flags(rt.renderFrame(at: 2 / 60)) == flags(before))
    }

    @Test func nativeVideoChangesOnlyExemptSurfaceStamps() throws {
        #expect(IMAGE_FLAG_INVERT == 64)
        let surface = NativeSurface()
        try surface.pushBytes(ByteFrame.synthetic(width: 4, height: 4, index: 1), frameId: 1)
        let rt = Runtime(state: surface, viewport: Vec2(40, 60), pixelScale: 1) { media, _ in
            col().sizeFull()
                .child(el().size(40, 20).nativeSurface(media))
                .child(el().size(40, 20).nativeSurface(media).ignoresInvertColors(false))
                .child(col().size(40, 20).ignoresInvertColors(true)
                    .child(el().size(40, 20).nativeSurface(media)))
        }
        let before = rt.renderFrame(at: 0).surfaces
        try #require(before.count == 3)
        #expect(before.allSatisfy { !$0.invertColors() && $0.opacity > 0 })
        rt.setInvertColors(true)
        let on = rt.renderFrame(at: 1 / 60).surfaces
        try #require(on.count == 3)
        #expect(on.map { $0.invertColors() } == [true, false, true])
        #expect(abs(on[0].opacity) == 1)
        #expect(on[0].stamp() != before[0].stamp())
        #expect(on[1].stamp() == before[1].stamp())
        rt.setInvertColors(false)
        let after = rt.renderFrame(at: 2 / 60).surfaces
        #expect(after.map { $0.stamp() } == before.map { $0.stamp() })
    }
}
