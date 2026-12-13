// crates/rune/src/runtime/paint/keep_pixels_tests.rs
import Foundation
import Dispatch
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Retaining still-image commands")
struct PixelCommandKeepTests {
    private let red: [UInt8] = [255, 0, 0, 255]
    private let blue: [UInt8] = [0, 0, 255, 255]

    private func solid(_ width: UInt32, _ height: UInt32, _ color: [UInt8]) -> Pixels {
        Pixels.fromRGBA(width: width, height: height, rgba: Array(repeating: color, count: Int(width * height)).flatMap { $0 })
    }

    @discardableResult private func paint<S>(
        _ rt: Runtime<S>, _ time: Double, source: SourceLocation = #_sourceLocation
    ) -> RenderFrame {
        let output = rt.stepToFrameOutput(at: time)
        let copy = rt.buildRenderFrame(frameOut: output, now: time, publishHitGeometry: true, fromMountedScene: true)
        let fresh = rt.buildRenderFrame(frameOut: output, now: time, freshRaster: true)
        let equal = copy.instances == fresh.instances
        #expect(equal, "still-image draw differs from a fresh paint", sourceLocation: source)
        #expect(copy.marks == fresh.marks, sourceLocation: source)
        #expect(rt.paintKeepMismatches == 0, sourceLocation: source)
        return copy
    }

    private func pixel(_ frame: RenderFrame) throws -> [UInt8] {
        let image = try #require(frame.instances.first { $0.params.y == KIND_IMAGE })
        let offset = 4 * (Int(image.uv.y) * frame.images.width + Int(image.uv.x))
        return Array(frame.images.texels[offset..<(offset + 4)])
    }

    @Test func changingTheCropOrTilingInvalidatesRetainedPixels() throws {
        let pixels = solid(4, 2, red)
        let rt = Runtime(state: 0, viewport: Vec2(12, 16), pixelScale: 1) { step, _ in
            let image: El<Int> = el().sizeFull().pixelsFit(pixels, .fill)
            switch step {
            case 1: return image.surfaceSnapCropOrigin()
            case 2: return image.surfaceAnchor(.end, .center)
            case 3: return image.pixelsWrap(pixels, rect: [0, 0, 4, 2], .repeat)
            case 4: return image.pixelsWrap(pixels, rect: [0, 0, 4, 2], .mirror)
            case 5: return image.pixelsWrap(pixels, rect: [1, 0, 4, 2], .mirror)
            default: return image
            }
        }
        rt.setPaintKeepStrict(true)
        var draws: [RenderInstance] = []
        for step in 0...5 {
            rt.update { state, _ in state = step }
            let frame = paint(rt, Double(step))
            draws.append(try #require(frame.instances.first { $0.params.y == KIND_IMAGE }))
            #expect(rt.paintCommands?.pixels.hits == 0)
            _ = paint(rt, Double(step) + 0.1)
            #expect(rt.paintCommands?.pixels.hits == 1)
        }
        #expect(draws[1].uv.x == draws[0].uv.x - 0.25)
        #expect(draws[1].uv.z == draws[0].uv.z && draws[1].uv.z == 1.5)
        #expect(draws[2].uv.x == draws[0].uv.x + 1.25)
        #expect(draws[3].params.w != draws[4].params.w)
        #expect(draws[5].border.x == draws[4].border.x + 1)
    }

    @Test(arguments: [true, false])
    func publishesResizeEvictionAndReloadCannotReplayOldTexels(_ copy: Bool) throws {
        let mutable = solid(2, 2, red), fixed = solid(2, 2, blue)
        let rt = Runtime(state: true, viewport: Vec2(100, 80)) { visible, _ in
            var panel: El<Bool> = row().key("panel").sizeFull().bg(.white)
            if visible { panel = panel.child(el().key("mutable").size(40, 40).pixels(mutable)) }
            return panel.child(el().key("fixed").size(40, 40).pixels(fixed))
        }
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(copy)
        let initial = paint(rt, 0)
        let same = paint(rt, 0.01)
        #expect(rt.paintCommands?.pixels.hits == 2)
        #expect(initial.imageRevision == same.imageRevision)
        #expect(rt.allShownPixelsCurrent)

        mutable.updateRects(width: 2, height: 2, src: blue + red + red + red, rects: [SIMD4(0, 0, 1, 1)])
        #expect(!rt.allShownPixelsCurrent)
        let patched = paint(rt, 0.02)
        #expect(rt.paintCommands?.pixels.hits == 1)
        #expect(try pixel(patched) == blue)
        #expect(try pixel(initial) == red)
        #expect(rt.allShownPixelsCurrent)
        paint(rt, 0.03)
        #expect(rt.paintCommands?.pixels.hits == 2)

        mutable.set(width: 1, height: 1, rgba: red)
        #expect(try pixel(paint(rt, 0.04)) == red)
        #expect(rt.paintCommands?.pixels.hits == 1)
        mutable.set(width: 0, height: 0, rgba: [])
        for time in [0.05, 0.06] {
            let empty = paint(rt, time)
            #expect(empty.instances.filter { $0.params.y == KIND_IMAGE }.count == 1)
            #expect(rt.paintCommands?.pixels.hits == 1)
        }
        mutable.set(width: 1, height: 1, rgba: blue)
        #expect(try pixel(paint(rt, 0.07)) == blue)
        paint(rt, 0.08)
        #expect(rt.paintCommands?.pixels.hits == 2)
        rt.imagePacker = .init()
        paint(rt, 0.09)
        #expect(rt.paintCommands?.pixels.hits == 0)
        rt.update { $0 = false; $1.instant() }
        paint(rt, 0.10)
        #expect(rt.paintCommands?.pixels.hits == 1)
        rt.update { $0 = true; $1.instant() }
        paint(rt, 0.11)
        #expect(rt.paintCommands?.pixels.hits == 1)
        rt.rest()
        #expect(try pixel(paint(rt, 0.12)) == blue)
    }

    @Test func fitFillTilesTintAndScrollAlwaysMatchFresh() {
        let pixels = solid(7, 3, red)
        for scale: Float in [1, 1.25, 1.5, 1.75, 2] {
            let rt = Runtime(state: 0, viewport: Vec2(180, 160), pixelScale: scale) { index, _ in
                col().key("scroll").sizeFull().scroll().clipRounded(5).child(
                    el().size(180, 460).shrink(0)
                        .child(el().key("fit").absolute(x: 4, y: 40).size(38, 36).rounded(9)
                            .pixelsFit(pixels, .fit))
                        .child(el().key("crop").absolute(x: 48, y: 46).size(37, 32)
                            .pixelsFit(pixels, .fill).pixelsTint(index.isMultiple(of: 2) ? .white : .black))
                        .child(el().key("tile").absolute(x: 90, y: 48).size(48, 30)
                            .pixelsWrap(pixels, rect: [1.25, 0.75, 3, 6], .mirror))
                )
            }
            rt.setPaintKeepStrict(true)
            rt.setWheelGlide(false)
            paint(rt, 0)
            for tick in 1...12 {
                let now = Double(tick) / 10
                rt.setPaintKeepCopies(tick.isMultiple(of: 2))
                rt.update { state, tx in state = tick; tx.instant() }
                rt.wheel(WheelEvent(dy: tick.isMultiple(of: 3) ? 12 : -6), at: Vec2(80, 40), now: now - 0.01)
                let frame = paint(rt, now)
                #expect(frame.instances.filter { $0.params.y == KIND_IMAGE }.count == 3)
                #expect((rt.paintCommands?.pixels.hits ?? 0) >= 2)
            }
        }
    }

    @Test func animatedAndLoadingImagesAreExcludedUntilStill() throws {
        let pixels = Pixels()
        let rt = Runtime(state: (), viewport: Vec2(32, 32)) { _, _ in
            el().key("animated").sizeFull().pixels(pixels)
        }
        rt.setPaintKeepCopies(true)
        paint(rt, 0)
        paint(rt, 0.125)
        #expect(rt.paintCommands?.pixels.hits == 0)
        let frames = [red, blue].map { color in
            AnimatedImageFrame(width: 1, height: 1, rgba: Data(color), durationSeconds: 0.125)
        }
        pixels.setDecoded(DecodedImage(id: "two", width: 1, height: 1, mips: [], frames: frames, loopCount: 0))
        for i in 0..<6 {
            let frame = paint(rt, 1 + Double(i) / 8)
            #expect(try pixel(frame) == (i.isMultiple(of: 2) ? red : blue))
            #expect(rt.paintCommands?.pixels.hits == 0)
        }
        pixels.set(width: 1, height: 1, rgba: red)
        paint(rt, 2)
        #expect(try pixel(paint(rt, 2.125)) == red)
        #expect(rt.paintCommands?.pixels.hits == 1)
    }
}

extension PixelCommandKeepTests {
    @Test func placementFollowsTheAtlasAndDoesNotOwnTheSource() throws {
        var clock = ImagePlayback()
        var atlas = WindowImageAtlas.Packer()
        func place(_ pixels: Pixels) throws -> WindowImageAtlas.Packer.Held {
            let value = clock.sample(pixels, at: 0)
            let sample = try #require(value)
            let entry = atlas.place(sample, for: pixels.id, drawnSize: SIMD2(4, 4), filter: .linear,
                                    source: pixels, retain: true)
            return try #require(entry.held)
        }
        let pixels = solid(4, 4, red)
        let original = try place(pixels)
        atlas.finishPixelPaint()
        atlas.beginPaint()
        let held = atlas.hold(original)
        #expect(held)
        atlas.finishPixelPaint()
        atlas.rest()
        #expect(atlas.canHold(original))
        pixels.set(width: 4, height: 4, rgba: Array(repeating: blue, count: 16).flatMap { $0 })
        #expect(!atlas.canHold(original))
        atlas.beginPaint()
        let current = try place(pixels)
        #expect(current.region == original.region && current.generation != original.generation)
        #expect(!atlas.canHold(original) && atlas.canHold(current))
        atlas.finishPixelPaint()
        atlas.beginPaint()
        atlas.finishPixelPaint()
        #expect(!atlas.canHold(current))
        var temporary: Pixels? = solid(1, 1, blue)
        weak let weakSource = temporary
        atlas.beginPaint()
        let dropped = try place(try #require(temporary))
        temporary = nil
        #expect(weakSource == nil && !atlas.canHold(dropped))
        atlas.finishPixelPaint()
    }

    @Test func threadedPublicationsStayAtomicInStrictMode() throws {
        let source = solid(1, 1, blue)
        let rt = Runtime(state: (), viewport: Vec2(18, 18)) { _, _ in
            el().key("moving").sizeFull().pixels(source)
        }
        rt.setPaintKeepStrict(true)
        _ = rt.renderFrame(at: 0)
        let colors = [blue, red]
        let workers = DispatchGroup()
        for index in 1...64 {
            workers.enter()
            DispatchQueue.global().async {
                defer { workers.leave() }
                for tick in 0..<64 {
                    source.set(width: 1, height: 1, rgba: colors[(index + tick) % 2])
                }
            }
            let frame = rt.renderFrame(at: Double(index) / 120)
            workers.wait()
            let sample = try pixel(frame)
            #expect(colors.contains(sample))
        }
        #expect(rt.paintKeepMismatches == 0)
    }
}

#if DEBUG
extension PixelCommandKeepTests {
    @Test func verificationReportsCorruptionButRejectsSupersededGenerations() throws {
        let source = solid(4, 4, red)
        let rt = Runtime(state: (), viewport: Vec2(16, 16)) { _, _ in el() }
        let keep = PixelCommandKeep()
        let id = NodeId(123)
        let box = SIMD4<Float>(0, 0, 16, 16)
        let element: El<Void> = el().pixels(source)
        let key = PixelCommandKeep.Key(
            size: SIMD2(16, 16), exact: .zero, radii: .zero, fit: element.pixelsFitMode,
            place: element.surfacePlace, snap: 1, flags: 0, tile: nil, wrap: nil)
        func draw(_ y: Float) throws -> PixelCommandKeep.Draw {
            try #require(rt.pixelCommand(source, node: id, keep: keep, el: element, box: SIMD4(0, y, 16, 16),
                exactSize: SIMD2(16, 16), radii: .zero, color: SIMD4(repeating: 1), flags: 0,
                clip: box, fade: .zero, scale: SIMD2(1, 1), snap: 1, visible: true, at: 0))
        }
        rt.setPaintKeepCopies(false)
        rt.setPaintKeepStrict(false)
        for y: Float in [0, 1.5] {
            _ = try draw(0)
            keep.begin()
            let old = try #require(keep.match(id, pixels: source, key: key))
            var bad = old.draw
            bad.command.uv.x += 1
            keep.record(id, key: key, origin: .zero, held: old.held, draw: bad, reused: false)
            keep.begin()
            let before = rt.paintKeepMismatches
            let verified = try draw(y)
            #expect(verified.command.uv == old.draw.command.uv)
            #expect(rt.paintKeepMismatches == before + 1)

            keep.record(id, key: key, origin: .zero, held: old.held, draw: bad, reused: false)
            keep.begin()
            source.set(width: 4, height: 4, rgba: Array(repeating: blue, count: 16).flatMap { $0 })
            _ = try draw(y)
            #expect(rt.paintKeepMismatches == before + 1)
            #expect(keep.hits == 0)
        }
    }
}
#endif
