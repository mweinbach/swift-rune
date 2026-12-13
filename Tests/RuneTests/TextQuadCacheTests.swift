// crates/rune/src/runtime/paint/quads_tests.rs
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Bounded glyph-quad replay")
struct TextQuadCacheTests {
    private typealias Draw = RetainedLabelDraws.Draw

    private func sample(_ n: Int) -> RenderInstance {
        RenderInstance(rect: SIMD4(Float(4 + n * 8), 8, 7, 13), radii: .zero,
                       fill: SIMD4(0.1, 0.2, 0.3, 0.4), border: .zero,
                       params: SIMD4(0, KIND_GLYPH, 0, 0.761),
                       uv: SIMD4(0.125, 0.25, 0.5, 0.75), clip: SIMD4(0, 0, 120, 60), fade: .zero)
    }

    @Test func compactDrawRebuildsOnlyFrameLocalCoordinates() {
        #expect(MemoryLayout<Draw>.stride == 56)
        for layout in [Float(0), 1, 2] {
            var expected = sample(0)
            expected.radii.x = layout
            let packed = Draw(instance: expected, page: 3)
            expected.rect.x += 17
            expected.rect.y -= 3
            expected.clip = SIMD4(10, 5, 120, 105)
            expected.fade = SIMD4(1, 2, 3, 4)
            let replay = packed.materialize(rect: expected.rect, clip: expected.clip, fade: expected.fade)
            let exact = withUnsafeBytes(of: replay) { a in
                withUnsafeBytes(of: expected) { b in a.elementsEqual(b) }
            }
            #expect(packed.page == 3)
            #expect(exact)
        }
    }

    private struct Position { var x: Float; var y: Float }

    private func translated(_ start: Position, _ scale: Float) -> Runtime<Position> {
        let rt = Runtime(state: start, viewport: Vec2(400, 240), pixelScale: scale) { p, _ in
            col().sizeFull().pl(p.x).pt(p.y).child(
                rich("steady textshifted cleanly", [
                    RichSpan(0..<6).color(.srgb(0.9, 0.4, 0.2)),
                    RichSpan(12..<19).color(.srgb(0.3, 0.8, 0.5))
                ]).key("label").w(300).font(TextStyle(size: 14, weight: 500))
            )
        }
        rt.setPaintKeepCopies(true)
        rt.textSystem.smoothing = .off
        return rt
    }

    @Test(arguments: [Float(1), 1.5, 2])
    func translatedQuadsPreserveBytesAndRefreshOnlyOnPhaseChange(scale: Float) throws {
        let start = Position(x: 8, y: 12)
        let cached = translated(start, scale), fresh = translated(start, scale)
        func compare(_ t: Double) throws -> SIMD4<Float> {
            fresh.labelDraws = [:]
            for rt in [cached, fresh] {
                rt.paintCommands = nil
                rt.clearRetainedPaint()
            }
            let a = cached.renderFrame(at: t), b = fresh.renderFrame(at: t)
            let exact = a.instances.withUnsafeBytes { lhs in b.instances.withUnsafeBytes { rhs in lhs.elementsEqual(rhs) } }
            #expect(exact)
            #expect(a.marks == b.marks)
            return try #require(a.instances.first { $0.primitiveKind == .glyph }?.rect)
        }
        let first = try compare(0)
        let id = try #require(cached.flatNodes.first { $0.key == "label" }?.nodeId)
        let steps: [(Float, Float)] = scale == 1.5
            ? [(9, 12), (11, 12)] : [(8, 13), (8, 16), (9, 16), (24, 35), (4, 6), (0, 0)]
        for (step, pair) in steps.enumerated() {
            let before = try #require(cached.labelDraws[id])
            for rt in [cached, fresh] {
                rt.update { p, tx in p = Position(x: pair.0, y: pair.1); tx.instant() }
            }
            let rect = try compare(Double(step + 1) / 120)
            let after = try #require(cached.labelDraws[id])
            let copied = before.draws.withUnsafeBufferPointer { old in
                after.draws.withUnsafeBufferPointer { new in old.baseAddress == new.baseAddress }
            }
            let phaseChanged = scale == 1.5 && step == 0
            #expect(copied != phaseChanged)
            if scale != 1.5 {
                #expect(rect.x - first.x == (pair.0 - start.x) * scale)
                #expect(rect.y - first.y == (pair.1 - start.y) * scale)
            }
        }
    }

    @Test func scrollingClippedLinesReusesMasksAndRefreshesFade() throws {
        func build() -> Runtime<Void> {
            let rt = Runtime(state: (), viewport: Vec2(340, 220), pixelScale: 2) { _, _ in
                var content: El<Void> = col().w(360).gap(6).py(8)
                let font = TextStyle(size: 12, weight: 400)
                for i in 0..<10 {
                    let label: El<Void> = text("Paragraph \(i): wrapped lines scrolling across the viewport clip boundary cleanly.")
                        .w(240).wrap(.wrap).font(TextStyle(size: 13, weight: 400)).key("p\(i)")
                    let clipped: El<Void> = text("truncated-long-identifier-row-\(i)-alpha-beta")
                        .w(84).truncate().font(font).key("tr\(i)")
                    let faded: El<Void> = text("faded-overflowing-title-row-\(i)-gamma-delta")
                        .w(84).truncateFade().font(font).key("tf\(i)")
                    content = content.child(label).child(row().w(180).gap(6).child(clipped).child(faded))
                }
                return col().sizeFull().pl(16).pt(24).child(
                    col().key("vp").size(280, 140).scrollY().scrollFade(.strength(20)).child(content)
                )
            }
            rt.textSystem.smoothing = .off
            rt.setPaintKeepCopies(true)
            return rt
        }
        let cached = build(), fresh = build()
        func compare(at t: Double) -> RenderFrame {
            for rt in [cached, fresh] {
                rt.paintCommands = nil
                rt.clearRetainedPaint()
            }
            fresh.labelDraws = [:]
            let a = cached.renderFrame(at: t), b = fresh.renderFrame(at: t)
            let exact = a.instances.withUnsafeBytes { x in b.instances.withUnsafeBytes { y in x.elementsEqual(y) } }
            #expect(exact)
            #expect(a.marks == b.marks)
            return a
        }
        let start = compare(at: 0)
        let initial = try #require(start.instances.first { $0.primitiveKind == .glyph }?.rect.y)
        var sawClipped = false
        for step in 0..<24 {
            let t = Double(step + 1) / 120
            let before = cached.labelDraws
            for rt in [cached, fresh] {
                rt.wheel(WheelEvent(dx: 0, dy: step < 16 ? -4 : 4, precise: true), at: Vec2(100, 80), now: t)
            }
            let draws = compare(at: t).instances
            if step == 0 {
                let shifted = try #require(draws.first { $0.primitiveKind == .glyph })
                #expect(shifted.rect.y != initial)
            }
            var reused = 0
            for (node, prior) in before {
                guard let next = cached.labelDraws[node] else { continue }
                let same = prior.draws.withUnsafeBufferPointer { p in
                    next.draws.withUnsafeBufferPointer { $0.baseAddress == p.baseAddress }
                }
                if same {
                    reused += 1
                    if next.clippedTo != nil && next.containsAllGlyphs { sawClipped = true }
                }
            }
            #expect(reused > 0)
        }
        #expect(sawClipped)
        cached.setPaintKeepCopies(false)
        cached.setPaintKeepStrict(true)
        for step in 0..<16 {
            let t = Double(step + 25) / 120
            cached.wheel(WheelEvent(dx: 0, dy: step < 8 ? -3 : 3, precise: true), at: Vec2(100, 80), now: t)
            _ = cached.renderFrame(at: t)
            #expect(cached.paintKeepMismatches == 0)
        }
    }

    @Test func revisingInkReusesTheUnsharedDrawBuffer() throws {
        let rt = Runtime(state: true, viewport: Vec2(420, 80), pixelScale: 1) { bright, _ in
            text("Change the ink without reallocating").key("label").w(400)
                .color(bright ? .white : .black)
        }
        rt.textSystem.smoothing = .off
        rt.setPaintKeepCopies(true)
        _ = rt.renderFrame(at: 0)
        let id = try #require(rt.flatNodes.first { $0.key == "label" }?.nodeId)
        func allocation() throws -> (UInt, Int) {
            let run = try #require(rt.labelDraws[id])
            return (run.draws.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }, run.draws.capacity)
        }
        let initial = try allocation()
        #expect(initial.1 >= 14)
        for step in 1...8 {
            rt.update { bright, tx in bright.toggle(); tx.instant() }
            _ = rt.renderFrame(at: Double(step) / 60)
            let result = try allocation()
            #expect(result.0 == initial.0 && result.1 == initial.1)
        }
    }

    @Test func stalePiecesRestAndLiveHeapAccounting() throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 120), pixelScale: 1) { _, _ in
            text("one\ntwo").w(220).byLine().key("lines")
        }
        rt.textSystem.smoothing = .off
        rt.setPaintKeepCopies(true)
        _ = rt.renderFrame(at: 0)
        let box = try #require(rt.nodeTextLayouts.values.first { $0.box.paragraphs != nil }?.box)
        let paragraphs = try #require(box.paragraphs)
        let plan = ParagraphDraws.Plan(paragraphs, inks: box.spanInks, rows: (0, 120),
                                       system: rt.textSystem, reveal: nil)
        let first = try #require(plan.pieces.first)
        let original = try #require(ParagraphDraws.Piece(node: NodeId(1), paragraph: first, plan: plan))
        let cache = try #require(rt.paragraphDraws)
        let atlas = rt.textSystem.glyphAtlas
        let paint = ParagraphDraws.Paint(origin: .zero, visible: SIMD4(0, 0, 240, 120), clip: SIMD4(0, 0, 240, 120),
                                         fade: .zero, ink: SIMD4(repeating: 1), opacity: 1, scale: 1,
                                         smoothing: .off, srgb: false, epoch: rt.textSystem.textEpoch)
        let large = (0..<80).map(sample)
        let refs: [GlyphUVFixup] = large.enumerated().map { ($0.offset, $0.element.uv, 7, 13, 0, false) }
        func write(_ id: UInt64, _ start: Int, _ n: Int) {
            var piece = original
            piece.key = .init(node: NodeId(id), start: start)
            cache.store(piece, paint: paint, glyphs: [], resets: atlas.resets, atlas: atlas,
                        instances: large.prefix(n), fixups: refs.prefix(n))
        }
        cache.clear()
        rt.syncPaintGauge()
        #expect(rt.commitGauges.textQuads.bytes == 0)
        cache.beginFrame()
        write(1, 0, 14)
        let initial = cache.bytes
        #expect(initial >= 14 * MemoryLayout<Draw>.stride)
        #if DEBUG
        let initialBuffer = try #require(cache.buffer(node: NodeId(1), start: 0))
        #endif
        write(2, 0, 7)
        write(3, 0, 7)
        cache.beginFrame()
        write(1, 0, 7)
        write(2, 1, 7)
        #if DEBUG
        let overwritten = try #require(cache.buffer(node: NodeId(1), start: 0))
        #expect(overwritten.address == initialBuffer.address)
        #endif
        cache.trim(idle: false) { _ in true }
        #expect(cache.count == 4)
        rt.syncPaintGauge()
        #expect(rt.commitGauges.textQuads.bytes >= Int64(cache.bytes))
        let before = cache.retainedBytes
        cache.trim(idle: true) { $0 != NodeId(3) }
        #expect(cache.count == 2)
        #expect(cache.cachedPages(node: NodeId(1), start: 0) != nil)
        #expect(cache.cachedPages(node: NodeId(2), start: 0) == nil)
        #expect(cache.cachedPages(node: NodeId(2), start: 1) != nil)
        #expect(cache.retainedBytes < before)
        #if DEBUG
        let compact = try #require(cache.buffer(node: NodeId(1), start: 0))
        #expect(compact.capacity < overwritten.capacity)
        #endif
        for id in 4..<1_800 { write(UInt64(id), 0, 18) }
        #expect(cache.count > ParagraphDraws.idleEntries)
        #expect(cache.bytes > ParagraphDraws.idleBytes)
        #expect(cache.bytes <= ParagraphDraws.maxBytes)
        cache.trim(idle: true) { _ in true }
        #expect(cache.count <= ParagraphDraws.idleEntries && cache.bytes <= ParagraphDraws.idleBytes)
        for _ in 0..<128 { cache.beginFrame() }
        #expect(cache.count == 0)
        cache.trim(idle: true) { _ in false }
        rt.syncPaintGauge()
        #expect(cache.retainedBytes == 0)
        #expect(rt.commitGauges.textQuads.bytes == 0)
    }
}
