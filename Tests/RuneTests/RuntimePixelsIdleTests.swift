// crates/rune/src/runtime/frame/pixels_fast_tests.rs
import Foundation
import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Skipping full paint for pixel-only changes")
struct RuntimePixelsIdleTests {
    private func solid(_ color: [UInt8], count: Int = 256) -> [UInt8] {
        Array(repeating: color, count: count).flatMap { $0 }
    }

    private func red() -> Pixels {
        Pixels.fromRGBA(width: 16, height: 16, rgba: solid([255, 0, 0, 255]))
    }

    @Test(arguments: [false, true])
    func sameSizePublicationsSkipTheTreeAndPreserveAdjacentCommands(_ cpu: Bool) throws {
        let stream = red(), steady = red()
        let runtime = Runtime(state: (), viewport: Vec2(320, 240), pixelScale: 1) { _, _ in
            var list: El<Void> = col().key("root").sizeFull().bg(.black)
            for i in 0..<48 {
                list = list.child(el().key("row-\(i)").size(200, 4).bg(.white))
            }
            return list.child(el().key("stream").absolute(x: 40, y: 50).size(32, 32).pixels(stream))
                .child(el().key("steady").absolute(x: 200, y: 140).size(32, 32).pixels(steady))
        }
        runtime.setRendererKind(cpu ? .cpu : .gpu)
        let initial = runtime.renderFrame(at: 0)
        let previous = try #require(SettledWindowFrame(initial, scale: 1))
        let image = try #require(initial.instances.first { $0.params.y == KIND_IMAGE && $0.rect.x == 40 })
        let slot = SIMD4<UInt32>(image.uv)
        let dirty = DirtyAtlasRect(page: Int(image.params.x), rect: slot, slot: slot)
        let painted = runtime.paintCount
        let commits = runtime.commitCount
        func refresh(_ step: Int, expected: DirtyAtlasRect, at source: SourceLocation = #_sourceLocation) -> RenderFrame {
            let frame = runtime.renderFrame(at: Double(step) / 60)
            #expect(runtime.paintCount == painted, sourceLocation: source)
            #expect(runtime.commitCount == commits, sourceLocation: source)
            #expect(runtime.pixelsBuildSkips == UInt64(step), sourceLocation: source)
            #expect(runtime.paintKeepLastKept == runtime.flatNodes.count, sourceLocation: source)
            #expect(runtime.paintKeepLastMisses == 0, sourceLocation: source)
            #expect(runtime.allShownPixelsCurrent, sourceLocation: source)
            #expect(frame.instances == initial.instances, sourceLocation: source)
            #expect(frame.imageDamage == .rects([expected]), sourceLocation: source)
            return frame
        }
        let green: [UInt8] = [0, 255, 0, 255]
        var rgba = solid(green)
        stream.set(width: 16, height: 16, rgba: rgba)
        let first = refresh(1, expected: dirty)
        #expect(try #require(SettledWindowFrame(first, scale: 1)) != previous)
        let offset = (Int(slot.y) * first.images.width + Int(slot.x)) * 4
        #expect(first.images.texels[offset..<(offset + 4)].elementsEqual(green))

        let orange: [UInt8] = [240, 120, 30, 255]
        for y in 6..<9 {
            let at = 4 * (16 * y + 4)
            rgba.replaceSubrange(at..<(at + 16), with: solid(orange, count: 4))
        }
        stream.updateRects(width: 16, height: 16, src: rgba, rects: [SIMD4(4, 6, 4, 3)])
        var patch = dirty
        patch.rect = SIMD4(slot.x + 4, slot.y + 6, 4, 3)
        let second = refresh(2, expected: patch)
        if !cpu {
            let source = try #require(second.images.sparseImages)
            try #require(source.pending.count == 1)
            #expect(source.pending[0].bytes == solid(orange, count: 12))
        }
        for step in 3...6 {
            let bytes = solid([UInt8(step), 100, 200, 255])
            stream.setShared(width: 16, height: 16, SharedPixelBytes(bytes))
            let shared = refresh(step, expected: dirty)
            if !cpu {
                let source = try #require(shared.images.sparseImages)
                try #require(source.pending.count == 1)
                #expect(source.pending[0].rect == slot)
                #expect(source.pending[0].bytes == bytes)
            }
        }
    }

    @Test func incompatibleGeometryColorEmptyAndCompetingChangesRequirePaint() throws {
        let fixed = red(), aspect = red()
        let opacity = Live<Float>(1), revision = ShapeRevision()
        let runtime = Runtime(state: 0, viewport: Vec2(240, 160), pixelScale: 1) { tick, _ in
            col().key("root").sizeFull().bg(.black)
                .child(el().key("fixed").size(32, 32).pixels(fixed))
                .child(el().key("aspect").w(40).pixelsFit(aspect, .fit))
                .child(el().key("opacity").size(16, 16).bg(.white).liveOpacity(opacity.binding))
                .child(el().key("shape").size(40, 12).shapeWithRev(revision) { _, _, shape in
                    shape.rect([0, 0, 4 + 4 * Float(revision.get()), 8], color: .white)
                })
                .child(text("tick \(tick)").key("label"))
        }
        _ = runtime.renderFrame(at: 0)
        let initial = runtime.paintCount
        func publish(_ red: UInt8) {
            fixed.set(width: 16, height: 16, rgba: solid([red, 100, 0, 255]))
        }
        publish(20)
        _ = runtime.renderFrame(at: 1.0 / 60)
        #expect(runtime.paintCount == initial)
        #expect(runtime.pixelsBuildSkips == 1)
        var step = 1
        func repaint(at source: SourceLocation = #_sourceLocation) {
            let before = runtime.paintCount
            step += 1
            _ = runtime.renderFrame(at: Double(step) / 60)
            #expect(runtime.paintCount == before + 1, sourceLocation: source)
            #expect(runtime.pixelsBuildSkips == 1, sourceLocation: source)
        }
        fixed.set(width: 32, height: 32, rgba: solid([0, 0, 255, 255], count: 1024))
        repaint()
        aspect.set(width: 16, height: 8, rgba: solid([255, 255, 0, 255], count: 128))
        repaint()
        fixed.setGamut(width: 32, height: 32, rgba: solid([255, 0, 0, 255], count: 1024), gamut: .displayP3)
        repaint()
        fixed.set(width: 0, height: 0, rgba: [])
        repaint()
        publish(10)
        repaint()
        publish(40)
        _ = opacity.set(0.5)
        repaint()
        publish(70)
        revision.bump()
        repaint()
        publish(100)
        runtime.update { tick, tx in tx.instant(); tick += 1 }
        repaint()
    }
}
