import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Rigid paint at fractional scales", .serialized)
struct RigidMotionPaintTests {
    static let scales: [Float] = [1, 1.1, 1.25, 1.375, 1.5, 1.6, 1.75, 1.875, 2]
    enum Movement: CaseIterable { case anchored, drag, live, contained }

    private static let quote = SVGIcon(viewBox: 16,
        body: #"<path d="M3 4h4v5H3zm6 0h4v5H9z" stroke="currentColor" stroke-width="1.5" fill="none"/>"#)

    private static func pill() -> El<Vec2> {
        row().key("pill").p(2).centerY().bg(.black.alpha(0.9))
            .child(row().key("btn").h(24).px(9).gap(6).centerY()
                .child(icon(quote, size: 16).color(.white))
                .child(text("Quote").font(TextStyle(size: 13, weight: 530).lh(20)).color(.white)))
    }

    private func metrics(_ frame: RenderFrame) throws -> (rect: SIMD4<Float>, offsets: [Float]) {
        let fill = try #require(frame.instances.first {
            $0.params.y == KIND_RECT && abs($0.fill.w - 0.9) < 0.02
        })
        let offsets = frame.instances.filter { $0.params.y == KIND_GLYPH }.map { $0.rect.y - fill.rect.y }
        try #require(offsets.count >= 6)
        return (fill.rect, offsets)
    }

    @Test(arguments: Movement.allCases, scales)
    func textAndIconStayWithThePill(_ movement: Movement, _ scale: Float) throws {
        let offset = Live(Vec2.zero)
        let rt = Runtime(state: Vec2.zero, viewport: Vec2(320, 280), pixelScale: scale) { position, _ in
            var root: El<Vec2> = el().sizeFull()
            let pill = Self.pill()
            switch movement {
            case .anchored:
                var list: El<Vec2> = col().key("scroll").size(300, 260).scrollY()
                for i in 0..<20 {
                    var item: El<Vec2> = el().key("r\(i)").size(260, 28)
                    if i == 3 { item = item.child(el().key("anchor").size(120, 20)) }
                    list = list.child(item)
                }
                root = root.child(list)
                return root.child(pill.anchoredFit("anchor", side: .bottom, align: .center, gap: 8))
            case .drag:
                return root.child(pill.absolute(x: 20, y: 24.3).offset(0, position.y).offsetMotion(.instant))
            case .live:
                return root.child(pill.absolute(x: 20, y: 24.3).liveOffset(offset))
            case .contained:
                return root.child(pill.absolute(x: 20 + position.x, y: 24.3 + position.y)
                    .motion(.none).paintContainedSelf())
            }
        }
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(true)
        let base = try metrics(rt.renderFrame(at: 0))
        var moved = false
        for i in 1...20 {
            let t = Double(i) / 60
            let position = Vec2(Float(i) * 0.29, Float(i) * 0.37)
            switch movement {
            case .anchored:
                rt.wheel(WheelEvent(dy: -0.37), at: Vec2(150, 120), now: t)
                if i == 10 { rt.update(at: t) { _, _ in } }
            case .live: offset.set(position)
            case .drag, .contained: rt.update(at: t) { value, _ in value = position }
            }
            let sample = try metrics(rt.renderFrame(at: t))
            if abs(sample.rect.y - base.rect.y) >= 1 { moved = true }
            try #require(sample.rect.w == base.rect.w)
            if movement == .contained { try #require(sample.rect.z == base.rect.z) }
            if movement == .drag || movement == .live {
                let info = try #require(rt.element(byKey: "pill"))
                try #require(abs(info.rect[1] - (24.3 + position.y)) <= 1.0 / 32)
                if movement == .live {
                    try #require(abs(info.rect[0] - (20 + position.x)) <= 1.0 / 32)
                }
            }
            try #require(sample.offsets.count == base.offsets.count)
            let drift = zip(sample.offsets, base.offsets).map { abs($0 - $1) }.max() ?? 0
            try #require(drift < 0.001, "glyphs moved relative to the pill at step \(i)")
        }
        #expect(moved)
        #expect(rt.paintKeepMismatches == 0)
    }

    @Test func nestedContainmentCountsTheOriginOnce() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().sizeFull().child(el().absolute(x: 0, y: 10.3).size(120, 120).paintContainedSelf()
                .child(el().absolute(x: 0, y: 10.3).size(100, 100).paintContained(0, 20.6)
                    .child(el().absolute(x: 0, y: 4.6).size(20, 10).bg(.black.alpha(0.9)))))
        }
        let box = try #require(rt.renderFrame(at: 0).instances.first { $0.params.y == KIND_RECT })
        #expect(box.rect.y == 26)
    }
}

extension RigidMotionPaintTests {
    private func box(_ frame: RenderFrame, alpha: Float = 1) throws -> SIMD4<Float> {
        try #require(frame.instances.first {
            $0.params.y == KIND_RECT && abs($0.fill.w - alpha) < 0.02
        }).rect
    }

    @Test(arguments: [1.25, 1.375, 2] as [Float])
    func springGlidesToAndFromWholePixels(_ scale: Float) throws {
        let rt = Runtime(state: Float.zero, viewport: Vec2(80, 80), pixelScale: scale) { offset, _ in
            el().sizeFull().child(el().size(10, 10).absolute(x: 1.6, y: 1.6).offset(0, offset)
                .offsetMotion(Spring(duration: 0.4, bounce: 0)).bg(.white))
        }
        var t = 0.0
        var y = try box(rt.renderFrame(at: t)).y
        for target in [10.2, 0] as [Float] {
            rt.update(at: t) { value, _ in value = target }
            for i in 1...120 {
                t += 1.0 / 120
                let next = try box(rt.renderFrame(at: t)).y
                if i == 1 { try #require(abs(next - y) < 0.3) }
                if i > 100 { try #require(abs(next - y) < 0.1) }
                y = next
            }
            #expect(y.rounded() == y)
            #expect(y == (1.6 * scale).rounded() + (target * scale).rounded())
        }
    }

    @Test(arguments: [1.25, 1.375, 1.75] as [Float])
    func scrollingKeepsFixedSiblingGap(_ scale: Float) throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 160), pixelScale: scale) { _, _ in
            var list: El<Void> = col().key("scroll").sizeFull().scrollY()
            for i in 0..<16 {
                var item: El<Void> = el().key("row-\(i)").size(180, 24)
                if i == 2 {
                    item = item
                        .child(el().key("sib").absolute(x: 0, y: 4).size(20, 16).bg(.black.alpha(0.6)))
                        .child(el().key("nudged").absolute(x: 30, y: 4).size(20, 16)
                            .offset(0, -3).bg(.black.alpha(0.8)))
                }
                list = list.child(item)
            }
            return list
        }
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(true)
        func gap(_ frame: RenderFrame) throws -> Float {
            try box(frame, alpha: 0.8).y - box(frame, alpha: 0.6).y
        }
        let base = try gap(rt.renderFrame(at: 0))
        for i in 1...20 {
            let t = Double(i) / 60
            rt.wheel(WheelEvent(dy: -0.37), at: Vec2(100, 80), now: t)
            let delta = try gap(rt.renderFrame(at: t))
            try #require(delta == base)
        }
        #expect(rt.paintKeepMismatches == 0)
    }

    @Test(arguments: [1.25, 1.375, 1.75] as [Float])
    func horizontalOffsetKeepsKnobCentered(_ scale: Float) throws {
        let rt = Runtime(state: Float.zero, viewport: Vec2(80, 60), pixelScale: scale) { dx, _ in
            el().sizeFull().child(el().size(44, 20).absolute(x: 3, y: 11.25).bg(.black)
                .child(el().size(16, 16).absolute(x: 2, y: 2).offset(dx, 0).bg(.white)))
        }
        var t = 0.0
        var frame = rt.renderFrame(at: t)
        for dx in [0, 18, 18.3, 0] as [Float] {
            rt.update(at: t) { value, _ in value = dx }
            for _ in 0..<80 {
                t += 1.0 / 120
                frame = rt.renderFrame(at: t)
            }
            let boxes = frame.instances.filter { $0.params.y == KIND_RECT && $0.fill.w > 0 }
            try #require(boxes.count == 2)
            let track = boxes[0].rect
            let knob = boxes[1].rect
            #expect(knob.y - track.y == track.y + track.w - (knob.y + knob.w))
        }
    }

    @Test func cachedOriginSurvives150UnrelatedUpdates() throws {
        struct Model { var off: Float = 10.2, tick = 0 }
        let rt = Runtime(state: Model(), viewport: Vec2(120, 80), pixelScale: 1.25) { model, _ in
            el().sizeFull()
                .child(el().key("card").size(20, 10).absolute(x: 1.15, y: 1.15).offset(0, model.off)
                    .offsetMotion(Spring(duration: 0.4, bounce: 0)).bg(.black))
                .child(el().key("pulse").size(10, 10).absolute(x: 80, y: 10)
                    .bg(model.tick.isMultiple(of: 2) ? .white : .black))
        }
        rt.setPaintKeepCopies(true)
        var frame = rt.renderFrame(at: 0)
        for tick in 1...150 {
            let t = Double(tick) / 60
            rt.update(at: t) { value, _ in value.tick = tick }
            frame = rt.renderFrame(at: t)
        }
        if PaintKeepSettings.process.enabled { #expect(rt.paintKeepLastKept > 0) }
        let before = try box(frame)
        try #require(before.z > 20)
        rt.update(at: 2.5) { value, _ in value.off = 0 }
        let after = try box(rt.renderFrame(at: 2.5 + 1.0 / 120))
        #expect(abs(after.y - before.y) < 0.3)
    }

    @Test func resizeAndOffsetStartTogether() throws {
        let rt = Runtime(state: Vec2(10, 0), viewport: Vec2(80, 80), pixelScale: 2) { size, _ in
            el().sizeFull().child(el().size(10, size.x).absolute(x: 1.15, y: 1.15).offset(0, size.y)
                .offsetMotion(Spring(duration: 0.4, bounce: 0)).bg(.white))
        }
        let before = try box(rt.renderFrame(at: 0))
        rt.update(at: 0) { value, _ in value = Vec2(10.2, 10.2) }
        let after = try box(rt.renderFrame(at: 1.0 / 120))
        #expect(abs((after.y + after.w) - (before.y + before.w)) < 0.4)
    }

    @Test func anchoredSpringStartsFromSnappedPose() throws {
        let rt = Runtime(state: Float.zero, viewport: Vec2(200, 200), pixelScale: 2) { off, _ in
            el().sizeFull()
                .child(el().key("anchor").absolute(x: 20, y: 20.15).size(60, 20))
                .child(el().key("pop").size(40, 20).bg(.black).offset(0, off)
                    .offsetMotion(Spring(duration: 0.4, bounce: 0))
                    .anchored("anchor", side: .bottom, align: .start, gap: 4))
        }
        let before = try box(rt.renderFrame(at: 0))
        rt.update(at: 0) { value, _ in value = 10.2 }
        let after = try box(rt.renderFrame(at: 1.0 / 120))
        #expect(abs(after.y - before.y) < 0.4)
    }
}

extension RigidMotionPaintTests {
    @Test(arguments: [1.25, 1.375, 1.5] as [Float])
    func containedResizeKeepsChildY(_ scale: Float) throws {
        let rt = Runtime(state: Float(100), viewport: Vec2(240, 200), pixelScale: scale) { width, _ in
            el().sizeFull()
                .child(el().key("card").absolute(x: 10.2, y: 24.3).size(width, 40)
                    .motion(Spring(duration: 0.3, bounce: 0)).paintContainedSelf().bg(.black.alpha(0.5))
                    .child(el().key("inner").absolute(x: 4, y: 2.2).size(20, 16).bg(.black.alpha(0.9))))
        }
        let initial = try box(rt.renderFrame(at: 0), alpha: 0.9)
        rt.update(at: 0) { value, _ in value = 140 }
        for i in 1...80 {
            let child = try box(rt.renderFrame(at: Double(i) / 120), alpha: 0.9)
            try #require(abs(initial.y - child.y) < 0.001)
        }
    }

    @Test(arguments: [1, 1.25, 1.375] as [Float])
    func containedRetargetKeepsChildInStep(_ scale: Float) throws {
        let rt = Runtime(state: Float(10.4), viewport: Vec2(240, 120), pixelScale: scale) { x, _ in
            el().sizeFull()
                .child(el().key("card").absolute(x: x, y: 10.4).size(40, 30)
                    .motion(Spring(duration: 0.4, bounce: 0)).paintContainedSelf().bg(.black.alpha(0.5))
                    .child(el().key("inner").absolute(x: 2.2, y: 2.2).size(16, 12).bg(.black.alpha(0.9))))
        }
        func positions(_ t: Double) throws -> (card: Float, child: Float) {
            let frame = rt.renderFrame(at: t)
            return try (box(frame, alpha: 0.5).x, box(frame, alpha: 0.9).x)
        }
        var previous = try positions(0)
        let gap = previous.child - previous.card
        rt.update(at: 0) { value, _ in value = 20.7 }
        for i in 0..<160 {
            if i == 20 { rt.update(at: Double(i) / 120) { value, _ in value = 30.2 } }
            let next = try positions(Double(i + 1) / 120)
            let step = -Float(0.001)..<(0.7 * scale)
            try #require(step.contains(next.card - previous.card), "card jumped at frame \(i)")
            try #require(step.contains(next.child - previous.child), "child jumped at frame \(i)")
            try #require(abs(next.child - next.card - gap) <= 1.0 / 32)
            previous = next
        }
        #expect(previous.card == (30.2 * scale).rounded())
        #expect(previous.child == previous.card + gap)
    }

    @Test(arguments: scales)
    func splitPaneWithNestedScroll(_ scale: Float) throws {
        let rt = Runtime(state: Vec2(40, 0), viewport: Vec2(240, 260), pixelScale: scale) { first, _ in
            var list: El<Vec2> = col().key("inner-scroll").wFull().h(120).scrollY()
            for i in 0..<12 {
                list = list.child(el().key("sr-\(i)").size(160, 22).bg(.black.alpha(0.5)))
            }
            let second: El<Vec2> = col().key("split-second").wFull().grow().minH(0)
                .motion(.none).paintContainedSelf().child(Self.pill()).child(list)
            return col().sizeFull()
                .child(el().key("split-first").wFull().h(first.x).motion(.none))
                .child(second)
        }
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(true)
        let initial = try metrics(rt.renderFrame(at: 0))
        for i in 1...15 {
            let t = Double(i) / 60
            rt.update(at: t) { value, _ in value.x = 40 + Float(i) * 0.37 }
            let sample = try metrics(rt.renderFrame(at: t))
            try #require(sample.rect.w == initial.rect.w)
            try #require(sample.offsets.count == initial.offsets.count)
            let drift = zip(sample.offsets, initial.offsets).map { abs($0 - $1) }.max() ?? 0
            try #require(drift < 0.001)
        }
        var reused = false
        for i in 16...23 {
            let t = Double(i) / 60
            rt.wheel(WheelEvent(dy: -0.37), at: Vec2(100, 180), now: t)
            _ = rt.renderFrame(at: t)
            reused = reused || rt.paintKeepLastKept > 0
        }
        if PaintKeepSettings.process.enabled { #expect(reused) }
        #expect(rt.paintKeepMismatches == 0)
    }
}

extension RigidMotionPaintTests {
    /// Measure the actual ink, including each glyph's raster phase. A rect-only
    /// check misses a one-phase jump when an edge crosses a 1/64 px boundary.
    @Test(arguments: [true, false])
    func horizontalGlideKeepsInkWithinOnePhase(_ heading: Bool) throws {
        let rt = Runtime(state: Float.zero, viewport: Vec2(280, 120), pixelScale: 2) { offset, _ in
            var card: El<Float> = col().absolute(x: 20, y: heading ? 20 : 30).p(heading ? 10 : 12)
                .bg(.white.mix(with: .black, t: 0.8)).offset(offset, 0)
                .offsetMotion(Spring(duration: heading ? 0.35 : 0.08, bounce: 0))
            if !heading { card = card.radius(10).border(1, .white.mix(with: .black, t: 0.6)) }
            let style = TextStyle(size: heading ? 24 : 13, weight: heading ? 600 : 500)
            return el().sizeFull().child(card.child(text(heading ? "Centered" : "Quiet harbor glides")
                .font(style).color(.white)))
        }
        rt.setFontSmoothing(.on)
        _ = rt.renderFrame(at: 0)
        let atlas = rt.textSystem.glyphAtlas
        let count = heading ? 180 : 600
        let hz: Double = heading ? 60 : 120
        var lo = Double.infinity, hi = -Double.infinity
        for i in 1...count {
            let t = Double(i) / hz
            let d = (heading ? 2.5 : -2.5) * (0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(count)))
            rt.update(at: t) { value, _ in value = Float(d) }
            let frame = rt.renderFrame(at: t)
            let card = try box(frame)
            var coverage = 0.0, weightedX = 0.0
            let stride = atlas.pagePixelSize.x
            var pages: [Int: [UInt8]] = [:]
            for glyph in frame.instances where glyph.params.y == KIND_GLYPH {
                let page = Int(glyph.params.z)
                if pages[page] == nil { pages[page] = atlas.pageData(page) }
                let bytes = try #require(pages[page])
                let u = Int(glyph.uv.x), v = Int(glyph.uv.y)
                let w = Int(glyph.rect.z), h = Int(glyph.rect.w)
                try #require((v + h - 1) * stride + u + w <= bytes.count)
                for y in 0..<h {
                    let start = (v + y) * stride + u
                    for x in 0..<w {
                        let ink = Double(bytes[start + x])
                        coverage += ink
                        weightedX += ink * (Double(glyph.rect.x) + Double(x) + 0.5)
                    }
                }
            }
            try #require(coverage > 0)
            let offset = weightedX / coverage - Double(card.x)
            lo = min(lo, offset)
            hi = max(hi, offset)
        }
        #expect(hi - lo <= 0.30)
    }
}
