import Foundation
import Testing
@testable import Rune

@Suite("Paint precision across pinned reflow", .serialized)
struct ScrollPhaseGlyphTests {
    private enum Layout: CaseIterable {
        case plain, noSnap, scaled, rotated, sameTail, replaceTail, appendTail,
             growingTail, growAndPad, nestedOuter, nestedInner, nestedBoth, animated, detached

        var nested: Bool { self == .nestedOuter || self == .nestedInner || self == .nestedBoth }
        var footer: Bool {
            self == .sameTail || self == .replaceTail || self == .appendTail || self == .growingTail || self == .growAndPad
        }
    }

    private struct State {
        var outer: Float = 0
        var inner: Float = 0
        var changeTail = false
    }

    private func viewport(_ layout: Layout, scale: Float, inset: Float) -> Runtime<State> {
        Runtime<State>(state: State(), viewport: Vec2(300, 420), pixelScale: scale) { value, _ in
            var title: El<State> = col().key("title").wFull().h(28)
                .child(text("Fixed title").key("ink").absolute(x: 0, y: inset))
            switch layout {
            case .scaled: title = title.scale(1.025)
            case .rotated: title = title.rotate(0.02)
            case .noSnap: title = title.pixelSnap(false)
            default: break
            }
            func stack() -> El<State> {
                let rows: El<State> = col().wFull().growth()
                return layout == .animated ? rows : rows.instantChanges()
            }
            if layout.nested {
                let before: El<State> = el().key("inner-before").h(230 + value.inner)
                title = col().key("inner").wFull().h(165).scrollY(stickBottom: true)
                    .child(stack().pb(33.3).child(before).child(title))
            }
            var spacer: El<State> = el().key("spacer").h(300 + value.outer)
            if layout == .detached { spacer = spacer.noScrollAnchor() }
            let pad: Float = layout == .growAndPad && value.changeTail ? 1.5 : 0
            var rows = stack().pb(43.90625 + pad).child(spacer).child(title)
            if layout.footer {
                let replaced = layout == .replaceTail && value.changeTail
                let growing = (layout == .growingTail || layout == .growAndPad) && value.changeTail
                rows = rows.child(el().key(replaced ? "new-footer" : "footer").h(growing ? 29.25 : 18))
                if layout == .appendTail && value.changeTail {
                    rows = rows.child(el().key("appended").h(11.25))
                }
            }
            var outer: El<State> = col().key("outer").size(300, 310).scrollY(stickBottom: true)
            if layout == .detached { outer = outer.scrollAnchor() }
            return col().size(300, 420).pt(40.25).child(outer.child(rows))
        }
    }

    private struct Sample {
        var glyphs: [Float]
        var offset: Double
        var title: Float
    }

    private func sample(
        _ runtime: Runtime<State>, _ layout: Layout, time: Double, reference: Bool = false
    ) throws -> Sample {
        let glyphs: [Float]
        if reference {
            let frame = runtime.frame(at: time)
            glyphs = frame.primitives.filter { $0.kind == .glyph }.map { $0.rect.y }
        } else {
            let frame = runtime.renderFrame(at: time)
            glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }.map { $0.rect.y }
        }
        #expect(runtime.paintKeepMismatches == 0)
        let title = try #require(runtime.element(byKey: "ink"))
        try #require(glyphs.count == 10)
        var offset: Double = 0
        for name in layout.nested ? ["outer", "inner"] : ["outer"] {
            let position = try #require(runtime.scrollOffsetF64(forKey: name))
            let maximum = try #require(runtime.scrollMaxF64(forKey: name))
            if layout != .detached {
                #expect(runtime.scrollPinned(forKey: name) == true)
                #expect(maximum.y > 0)
                #expect(abs(position.y - maximum.y) < 0.001)
            } else {
                #expect(maximum.y - position.y > 10)
            }
            offset += position.y
        }
        return Sample(glyphs: glyphs, offset: offset, title: title.rect[1])
    }

    private func compare(
        _ layout: Layout, scale: Float, delta: Float, inset: Float = 3.90625, reference: Bool = false
    ) throws {
        let control = viewport(layout, scale: scale, inset: inset)
        let changed = viewport(layout, scale: scale, inset: inset)
        for runtime in [control, changed] {
            _ = runtime.renderFrame(at: 0)
            if layout == .detached {
                runtime.update(at: 0.01) { _, tx in tx.scrollToY("outer", 29) }
                for i in 1...90 { _ = runtime.renderFrame(at: 0.01 + Double(i) / 120) }
            }
        }
        let a = try sample(control, layout, time: 1, reference: reference)
        let b = try sample(changed, layout, time: 1, reference: reference)
        #expect(a.glyphs == b.glyphs)
        for (step, open) in [true, false].enumerated() {
            let now = 2 + 2 * Double(step)
            let shift = open ? delta : 0
            control.update(at: now) { value, _ in value.changeTail = true }
            changed.update(at: now) { value, _ in
                value.changeTail = true
                value.outer = layout == .nestedInner ? 0 : shift
                value.inner = (layout == .nestedInner || layout == .nestedBoth) ? shift : 0
            }
            if layout == .animated {
                for i in 0..<120 {
                    let t = now + Double(i) / 120
                    _ = control.renderFrame(at: t)
                    _ = changed.renderFrame(at: t)
                }
            }
            let t = layout == .animated ? now + 1 : now
            let x = try sample(control, layout, time: t, reference: reference)
            let y = try sample(changed, layout, time: t, reference: reference)
            let expected = Double(shift) * (layout == .nestedBoth ? 2 : 1)
            let detail = "layout=\(layout) scale=\(scale) inset=\(inset) shift=\(shift) reference=\(reference)"
            #expect(abs(y.offset - x.offset - expected) < 0.001, Comment(rawValue: detail))
            #expect(abs(x.title - y.title) * scale < 0.05, Comment(rawValue: detail))
            #expect(x.glyphs == y.glyphs, Comment(rawValue: detail))
            if layout == .detached {
                let viewport = try #require(changed.flatNodes.first { $0.key == "outer" })
                #expect(!changed.pixelSnapGlides.hasActiveRigid(viewport.nodeId), Comment(rawValue: detail))
                #expect(changed.slice2State.scrollModes[viewport.path]?.hand.direct == true)
            }
        }
    }

    @Test func anchoredReflowDoesNotStartARigidDrag() throws {
        for reference in [false, true] {
            try compare(.detached, scale: 1.25, delta: 0.375, reference: reference)
            try compare(.detached, scale: 1.8, delta: 8.375, reference: reference)
        }
    }

    @Test func mixedTailAndNestedViewports() throws {
        for layout in Layout.allCases {
            try compare(layout, scale: 1.8, delta: 8.375)
        }
    }

    @Test func classicPaintAndProductionBothHoldGlyphs() throws {
        for reference in [false, true] {
            try compare(.plain, scale: 1.25, delta: 0.375, reference: reference)
            try compare(.plain, scale: 1.8, delta: 8.375, reference: reference)
        }
    }

    @Test(arguments: [1.25, 1.5, 1.6, 1.75, 1.8, 1.98, 2.0, 2.25] as [Float])
    func fractionalScaleAndSubpixelSweep(_ scale: Float) throws {
        for (i, delta) in [8.375, 0.375, 1.7, 13.125].enumerated() {
            for step in stride(from: i, to: 64, by: 16) {
                let inset = 3.90625 + Float(step) / (64 * scale)
                try compare(.plain, scale: scale, delta: Float(delta), inset: inset)
            }
        }
    }
}
