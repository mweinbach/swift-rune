import Testing
@testable import Rune

@Suite struct CpuBootScroll2DTests {
    private typealias V = SIMD4<Float>
    private let width = 581
    private let height = 363
    private let clear = V(0.07, 0.08, 0.11, 1)

    private func box(_ rect: V, _ fill: V, _ clip: V = NO_CLIP) -> RenderInstance {
        RenderInstance(rect: rect, fill: fill, params: V(0, KIND_RECT, 0, 1), clip: clip)
    }

    private func pane(x: Float, y: Float, edge: Float, overlay: Bool) -> CpuBootScene {
        let clip = V(edge, 33.5, Float(width) - 7.5, Float(height) - 6)
        var instances = [
            box(V(0, 0, Float(width), Float(height)), clear),
            box(V(0, 0, Float(width), clip.y), V(0.11, 0.13, 0.17, 1)),
            box(V(0, clip.y, edge, clip.w - clip.y), V(0.09, 0.10, 0.14, 1))
        ]
        for col in 0..<18 {
            let left = Float(col * 40) + x - 48
            let fill = V(0.16 + Float(col * 29 % 60) / 100, 0.20 + Float(col * 43 % 55) / 100,
                         0.24 + Float(col * 61 % 55) / 100, 1)
            instances.append(box(V(left, y + 8, 32, 376), fill, clip))
            for row in 0..<8 {
                let accent = V(1 - fill.x, 0.25 + Float(row) * 0.08, fill.y, 1)
                instances.append(box(V(left + 6, y + 13 + Float(row * 48), 18, 20), accent, clip))
            }
        }
        if overlay {
            var pane = box(V(175, 110, 199, 77), V(0.14, 0.035, 0.25, 0.66))
            pane.radii = V(repeating: -24)
            instances.append(pane)
            instances.append(box(V(260, 130, 40, 6), V(1, 1, 1, 1)))
        }
        return CpuBootScene(instances: instances, size: (width, height), clear: clear)
    }

    private func apply(_ plan: CpuBootUploadPlan, _ target: CpuBootTarget, to canvas: inout [UInt8]) {
        let stride = target.stride
        if let copy = plan.blit {
            let old = canvas
            let length = 4 * Int(copy.width)
            for line in 0..<Int(copy.height) {
                let src = (line + Int(copy.srcY)) * stride + Int(copy.srcX) * 4
                let dst = (line + Int(copy.dstY)) * stride + Int(copy.dstX) * 4
                canvas[dst..<(dst + length)] = old[src..<(src + length)]
            }
        }
        for bounds in plan.uploads {
            for line in Int(bounds[1])..<Int(bounds[3]) {
                let range = (line * stride + Int(bounds[0]) * 4)..<(line * stride + Int(bounds[2]) * 4)
                canvas[range] = target.pixels[range]
            }
        }
    }

    @Test func panWithChangingSidebarClipAndStationaryOverlay() throws {
        let painter = CpuPainter(threads: 3)
        let size = (UInt32(width), UInt32(height))
        let stride = width * 4 + 28
        let blank = CpuBootTarget(width: width, height: height, stride: stride,
                                  pixels: Array(repeating: 0xcd, count: stride * height))
        var target = blank, canvas = blank.pixels
        var origin = SIMD2<Int32>.zero
        for (offset, edge, overlay) in [
            (SIMD2<Int32>(0, 0), Float(41), false),
            (SIMD2(17, 0), 41, false),
            (SIMD2(-31, 0), 41, true),
            (SIMD2(-15, 19), 57, true),
            (SIMD2(13, -11), 57, true),
            (SIMD2(13, 3), 57, false),
        ] {
            let scene = pane(x: Float(offset.x), y: Float(offset.y), edge: edge, overlay: overlay)
            let painted = try painter.paint(scene, into: &target)
            let plan = painter.uploadPlan(painted, size: size)
            #expect(plan.presentRects == painted.rects)
            if offset != origin {
                let shift = offset &- origin
                #expect(painted.scrollShift == shift)
                let copy = try #require(plan.blit)
                #expect(copy.isValid(for: size))
                #expect(Int(copy.dstX) - Int(copy.srcX) == Int(shift.x))
                #expect(Int(copy.dstY) - Int(copy.srcY) == Int(shift.y))
                #expect(plan.presentRects.contains(where: {
                    $0[0] <= copy.dstX && $0[1] <= copy.dstY && $0[2] >= copy.dstRect[2] && $0[3] >= copy.dstRect[3]
                }))
            }
            apply(plan, target, to: &canvas)
            var fresh = blank
            _ = try CpuBoot.paint(scene, into: &fresh, threads: 1)
            #expect(target.pixels.elementsEqual(fresh.pixels))
            #expect(canvas.elementsEqual(fresh.pixels))
            origin = offset
        }

        let fractional = pane(x: Float(origin.x) + 0.25, y: Float(origin.y), edge: 57, overlay: false)
        let painted = try painter.paint(fractional, into: &target)
        #expect(painted.scrollShift == nil)
        var fresh = blank
        _ = try CpuBoot.paint(fractional, into: &fresh, threads: 1)
        #expect(target.pixels.elementsEqual(fresh.pixels))
        #expect(try painter.paint(fractional, into: &target).dirtyTiles == 0)
    }

    @Test func axisKeysFollowEveryPointField() {
        for kind in [KIND_RECT, KIND_SEGMENT, KIND_TRIANGLE, KIND_IMAGE, KIND_GLYPH, KIND_LAYER] {
            var item = box(V(20, 42, 12, 16), V(1, 0, 1, 1), V(1, 2, 220, 240))
            item.params.y = kind
            item.radii = V(21, 41, 8, 9)
            item.border = V(17, 19, 36, 48)
            item.uv = V(12, 18, 0, 0)
            var other = item
            other.translateGeometry(dx: 11, dy: 0)
            #expect(CpuBootScroll.key(of: item, axis: .horizontal) == CpuBootScroll.key(of: other, axis: .horizontal))
            #expect(CpuBootScroll.movedBy(other, item, dx: 11, dy: 0))
            other.translateGeometry(dx: 0, dy: -7)
            #expect(CpuBootScroll.key(of: item, axis: .both) == CpuBootScroll.key(of: other, axis: .both))
            #expect(CpuBootScroll.movedBy(other, item, dx: 11, dy: -7))
            other.fill.x = 0.2
            #expect(!CpuBootScroll.movedBy(other, item, dx: 11, dy: -7))
        }
    }

    @Test func invalidScrollSourcesAreRejectedBeforeAnyCopy() throws {
        let size: (UInt32, UInt32) = (320, 200)
        let rect: [UInt32] = [20, 40, 275, 182]
        let plan = try #require(CpuBootScrollBlit(rect, dx: 20, dy: -18, size: size))
        #expect(plan.srcRect == [0, 58, 255, 200] && plan.dstRect == rect)
        #expect(!plan.isValid(for: (320, 199)))
        for d in [SIMD2<Int32>(0, 0), SIMD2(21, -18), SIMD2(-46, 0), SIMD2(0, 41), SIMD2(0, -19),
                  SIMD2(.min, .max), SIMD2(.max, .min)] {
            #expect(CpuBootScrollBlit(rect, dx: d.x, dy: d.y, size: size) == nil)
        }
    }
}
