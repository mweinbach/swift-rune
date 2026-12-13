import Testing
@testable import Rune

@Suite struct CpuBootUploadTests {
    private typealias V = SIMD4<Float>

    private func rect(_ bounds: V, _ color: V, _ clip: V = NO_CLIP) -> RenderInstance {
        RenderInstance(rect: bounds, fill: color, params: V(0, KIND_RECT, 0, 1), clip: clip)
    }

    private func list(_ y: Float, top: Bool = false, bottom: Bool = false) -> CpuBootScene {
        let clip = V(18, 147, 1064, 1917)
        let clear = V(0.08, 0.09, 0.11, 1), bar = V(0.12, 0.13, 0.16, 1)
        let a = V(0.2, 0.6, 0.95, 1), b = V(0.95, 0.35, 0.2, 1)
        var instances = [
            rect(V(0, 0, 1082, 2064), clear), rect(V(0, 0, 1082, clip.y), bar),
            rect(V(24, 24, 72, 32), top ? b : a)
        ]
        for i in 0..<72 {
            let card = V(34, clip.y + 12 + Float(i) * 84 - y, 1014, 68)
            let fill = V(0.16 + Float(i * 37 % 50) / 100, 0.18 + Float(i * 53 % 50) / 100,
                         0.22 + Float(i * 71 % 50) / 100, 1)
            instances.append(rect(card, fill, clip))
            let accent = V(1 - fill.x, 0.4 + Float(i % 5) * 0.1, fill.y, 1)
            instances.append(rect(V(46, card.y + 14, 48 + Float(i % 7) * 24, 14), accent, clip))
        }
        instances.append(rect(V(0, clip.w, 1082, 147), bar))
        instances.append(rect(V(986, clip.w + 24, 72, 32), bottom ? b : a))
        return CpuBootScene(instances: instances, size: (1082, 2064), clear: clear)
    }

    private func fractional(_ y: Float) -> CpuBootScene {
        let clip = V(20.5, 52.5, 381.25, 540.75)
        let clear = V(0.06, 0.07, 0.09, 1)
        var instances = [rect(V(0, 0, 401, 593), clear)]
        for i in 0..<24 {
            let row = 20 + Float(i) * 40 - y
            let fill = V(0.2 + Float(i % 4) * 0.15, 0.35, 0.75 - Float(i % 5) * 0.1, 1)
            instances.append(rect(V(clip.x + 8, row, 320, 28), fill, clip))
            // This marker shares a tile with the fractional clip edge.
            instances.append(rect(V(4, row + 6, 10, 12), V(0.95, 0.75, 0.2, 1)))
        }
        instances.append(rect(V(140, 250, 110, 28), V(0.9, 0.15, 0.4, 1)))
        return CpuBootScene(instances: instances, size: (401, 593), clear: clear)
    }

    private func uploaded(_ rects: [[UInt32]]) -> Int {
        rects.reduce(0) { $0 + Int($1[2] - $1[0]) * Int($1[3] - $1[1]) }
    }

    private func apply(_ plan: CpuBootUploadPlan, _ target: CpuBootTarget, to output: inout [UInt8]) {
        let stride = target.stride
        if let b = plan.blit {
            let source = output
            let bytes = Int(b.width) * 4
            for row in 0..<Int(b.height) {
                let src = (Int(b.srcY) + row) * stride + Int(b.srcX) * 4
                let dst = (Int(b.dstY) + row) * stride + Int(b.dstX) * 4
                output[dst..<(dst + bytes)] = source[src..<(src + bytes)]
            }
        }
        for r in plan.uploads {
            for row in Int(r[1])..<Int(r[3]) {
                let start = row * stride + Int(r[0]) * 4
                let end = row * stride + Int(r[2]) * 4
                output[start..<end] = target.pixels[start..<end]
            }
        }
    }

    @Test func bothDirectionsMixedDamageJumpsAndRecolor() throws {
        let painter = CpuPainter(threads: 2)
        var target = CpuBootTarget(width: 1082, height: 2064)
        var canvas = target.pixels
        var lastPlan: CpuBootUploadPlan?
        var windows = WindowsCPUUpload()
        func draw(_ scene: CpuBootScene, shift: Int32? = nil, reduction: Int = 0) throws -> Int {
            let painted = try painter.paint(scene, into: &target)
            let plan = painter.uploadPlan(painted, size: (1082, 2064))
            #expect(painted.scrolled?.0 == shift)
            #expect((plan.blit != nil) == (shift != nil))
            windows.prepare(visible: painted.rects, plan: plan)
            let edges: ([[UInt32]]) -> [Int32] = { $0.flatMap { $0.map(Int32.init(clamping:)) } }
            #expect(windows.damage == edges(painted.rects))
            if let copy = plan.blit {
                let expected = [copy.srcX, copy.srcY, copy.dstX, copy.dstY, copy.width, copy.height]
                #expect(windows.scroll == expected.map(Int32.init(clamping:)))
                #expect(windows.strips == edges(plan.uploads))
            } else {
                #expect(windows.scroll.isEmpty && windows.strips.isEmpty)
            }
            apply(plan, target, to: &canvas)
            var fresh = CpuBootTarget(width: 1082, height: 2064)
            _ = try CpuPainter(threads: 1).paint(scene, into: &fresh)
            #expect(canvas.elementsEqual(fresh.pixels))
            if reduction > 0 {
                #expect(uploaded(plan.uploads) * reduction < uploaded(painted.rects))
            }
            lastPlan = plan
            return uploaded(plan.uploads)
        }
        #expect(try draw(list(400)) == 1082 * 2064)
        _ = try draw(list(442), shift: -42, reduction: 10)
        let saved = try #require(lastPlan)
        _ = try draw(list(385), shift: 57, reduction: 10)
        _ = try draw(list(2600))
        _ = try draw(list(2636, top: true, bottom: true), shift: -36, reduction: 4)
        #expect(try draw(list(2636, top: true, bottom: true)) == 0)
        let changed = try draw(list(2636, bottom: true))
        #expect(changed > 0 && changed < 64 * 64 * 4)
        #expect(saved.blit != nil && !saved.uploads.isEmpty)
    }

    @Test func fractionalDPRAndStraddlingTiles() throws {
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 401, height: 593)
        var canvas = target.pixels, fallback = target.pixels
        for (i, y) in [100, 126, 100, 152].enumerated() {
            let frame = fractional(Float(y))
            let painted = try painter.paint(frame, into: &target)
            let plan = painter.uploadPlan(painted, size: (401, 593))
            #expect((plan.blit != nil) == (i != 0))
            apply(plan, target, to: &canvas)
            apply(.init(blit: nil, uploads: painted.rects), target, to: &fallback)
            var fresh = CpuBootTarget(width: 401, height: 593)
            _ = try CpuPainter(threads: 1).paint(frame, into: &fresh)
            #expect(canvas.elementsEqual(fresh.pixels))
            #expect(fallback.elementsEqual(fresh.pixels))
        }
    }

    @Test func webDescriptorPreservesUnshiftedFallbackAndSkipsTransparentCopies() throws {
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: 65_536, alignment: 8)
        defer { bytes.deallocate() }
        for transparent in [false, true] {
            let web = WebCPUCanvas(transparent: transparent)
            func draw(_ scroll: Float) throws -> Int {
                let frame = RenderFrame(width: 401, height: 593, srgbBlend: true, instances: fractional(scroll).instances)
                try web.paint(frame, smoothing: .classic, compositor: false, force: false)
                return web.writeBlit { $0 <= 65_536 ? bytes : nil }
            }
            #expect(try draw(100) == 0)
            let length = try draw(126)
            if transparent {
                #expect(length == 0)
                #expect(web.copyRGBA(rect: 8, row: 0, count: 1) { _ in bytes } == 0)
            } else {
                try #require(length >= 44)
                let words = bytes.assumingMemoryBound(to: UInt32.self)
                let count = Int(UInt32(littleEndian: words[6]))
                #expect(count <= 8 && length == 28 + 16 * count)
                #expect(UInt32(littleEndian: words[1]) == UInt32(littleEndian: words[3]) + 26)
                let w = Int(UInt32(littleEndian: words[9]) - UInt32(littleEndian: words[7]))
                #expect(web.copyRGBA(rect: 8, row: 0, count: 1) { _ in bytes } == 4 * w)
            }
            let fallback = try #require(web.rects.first)
            #expect(web.copyRGBA(rect: 0, row: 0, count: 1) { _ in bytes } == Int(fallback[2] - fallback[0]) * 4)
            #expect(try draw(126) == 0)
        }
    }

    @Test func rejectsOutOfBoundsOrEmptyCopies() {
        let size: (UInt32, UInt32) = (320, 260)
        for dy: Int32 in [0, 2, -2, .min, .max] {
            #expect(CpuBootScrollBlit([0, 1, 320, 259], dy: dy, size: size) == nil)
        }
        for rect: [UInt32] in [[], [0, 2, 320], [0, 2, 321, 259], [0, 2, 320, 261], [0, 2, 0, 259], [0, 3, 1, 2]] {
            #expect(CpuBootScrollBlit(rect, dy: 1, size: size) == nil)
        }
    }
}
