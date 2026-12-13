// crates/rune/src/runtime/paint/{build/scroll_pose,pixel_snap/rigid_target}_tests.rs
// crates/rune/tests/stationary_fold_paint_stability.rs
import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Fractional scroll phases during folds", .serialized)
struct FoldPhasePrecisionTests {
    @Test func fractionalReflowKeepsTheSuffixOnTheRestingGrid() throws {
        for scale: Float in [1.25, 1.5, 1.75, 1.8, 1.8125, 2] {
            let s = Double(scale)
            func draw(_ value: Double) -> Double {
                Double(Float((value * 64 * s).rounded()) / (64 * scale))
            }
            let previous = draw(1128)
            let rigid = PixelSnap.quantizeWide(-previous * s)
            let correction = floor(rigid + 0.5) - rigid
            let top = floor(PixelSnap.quantizeWide(1632 * s) + 0.5) + floor(rigid + 0.5)
            for delta: Double in [46, 56, 83, 164] {
                for step in 1...200 {
                    let current = Double(Float(delta * Double(step) / 201))
                    let drawn = draw(1128 + current)
                    let dy = Float(current - delta)
                    let quant = (drawn - Double(dy) - previous - delta) * s
                    let phase = SnapPhase.paired(phase: SnapPhase.remainder(delta * s), quant: quant, shift: 0)
                    var inherited = PixelSnap.Inherit()
                    inherited.inScroll = true
                    inherited.combinePhase(phase)
                    inherited.scrollWide(by: -drawn)
                    inherited.grow(dy)
                    let motion = inherited.rigidPixels(scale: scale).y + correction
                    let free = PixelSnap.quantizeWide((1632 + delta) * s - inherited.exactPhase)
                    let observed = floor(free + 0.5) + motion
                    try #require(top.bitPattern == observed.bitPattern, "scale \(scale), delta \(delta), step \(step)")
                }
            }
        }
    }

    private struct State {
        var open = true
        var before: Float = 500
    }

    @Test(arguments: [Float(1), 1.25, 1.5, 1.75, 2])
    func bottomClampLocksTheShuttingHeaderWithoutChangingPhase(scale: Float) throws {
        let rt = Runtime(state: State(), viewport: Vec2(300, 320), pixelScale: scale) { state, _ in
            var fold: El<State> = col().key("fold").wFull().foldGlide(Spring(duration: 0.2, bounce: 0))
                .child(row().key("hdr").wFull().h(28).bg(.white).stickyTop(0).child(text("Header").color(.black)))
            if state.open { fold.pushChild(el().key("body").wFull().h(600)) }
            let stack: El<State> = col().key("stack").wFull().growth().child(fold)
                .child(el().key("after").wFull().h(800))
            return col().key("scroll").sizeFull().scrollY(stickBottom: true)
                .child(col().wFull().child(el().key("before").wFull().h(state.before)).child(stack))
        }
        rt.setSystemReducedMotion(false)
        _ = rt.renderFrame(at: 0)
        rt.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: 660) }
        for frame in 1...6 { _ = rt.renderFrame(at: Double(frame) / 60) }
        let path = try #require(rt.flatNodes.first { $0.key == "scroll" }?.path)
        #expect(!rt.wasPinnedToBottom.contains(path))
        #expect(rt.snapPhases[path]?.currentPhase == 0)
        rt.update { state, tx in
            state.open = false
            state.before = 489
            tx.keepOnScreen("hdr")
            tx.animated()
        }
        var locked = false
        var moved = false
        for frame in 0..<90 {
            _ = rt.renderFrame(at: Double(frame + 6) / 60)
            let node = try #require(rt.flatNodes.first { $0.key == "scroll" })
            if frame == 0 {
                let fold = try #require(rt.foldHeaders.first)
                let entry = try #require(rt.growthRows[fold.key])
                #expect(entry.track.give == nil)
                #expect(entry.track.isShut)
            }
            try #require(rt.snapPhases[path]?.currentPhase == 0, "frame \(frame)")
            if rt.scrollOffset(forKey: "scroll").y < 499.9 { moved = true }
            let motion = rt.scrollRigidMotionY(node)
            if motion.holdCorrection && motion.targetEnd { locked = true }
            if frame > 5 && !rt.isAnimating { break }
        }
        #expect(!rt.isAnimating)
        #expect(locked && moved)
        #expect(abs(rt.scrollOffset(forKey: "scroll").y - 489) < 0.05)
        #expect(!rt.pixelSnapGlides.isEasing)
    }

    @Test(arguments: [Float(1), 1.75, 1.8125])
    func detachedOffscreenGrowthDoesNotShiftTheReader(scale: Float) throws {
        func make() -> Runtime<Float> {
            let rt = Runtime(state: Float(20), viewport: Vec2(400, 600), pixelScale: scale) { height, _ in
                let label: El<Float> = row().key("label").h(28).centerY().child(text("Held"))
                let rows: El<Float> = col().wFull().growth()
                    .child(el().key("above").h(1600)).child(label)
                    .child(el().key("gap").h(210)).child(el().key("tail").h(height).streaming(true))
                return col().key("v").sizeFull().scrollY(stickBottom: true).child(rows)
            }
            rt.setWheelGlide(true)
            _ = rt.renderFrame(at: 0)
            for i in 1...75 { _ = rt.renderFrame(at: Double(i) / 60) }
            return rt
        }
        let a = make()
        let b = make()
        var compared = 0
        for i in 0..<120 {
            let dy: Float = i == 0 ? 186 : (i == 12 ? 12 : ([24, 32, 45, 60, 75].contains(i) ? 3 : 0))
            if dy > 0 {
                for rt in [a, b] {
                    rt.wheel(WheelEvent(dy: dy, precise: true), at: Vec2(165, 300), now: rt.currentTime)
                }
            }
            if i % 7 == 2 && i < 90 {
                b.update { height, tx in height += 34; tx.animated() }
                _ = a.renderFrame(at: a.currentTime)
                _ = b.renderFrame(at: b.currentTime)
            }
            let t = 1.25 + Double(i + 1) / 120
            let baseline = a.renderFrame(at: t).instances.filter { $0.params.y == KIND_GLYPH }.map(\.rect)
            let changed = b.renderFrame(at: t).instances.filter { $0.params.y == KIND_GLYPH }.map(\.rect)
            try #require(baseline == changed, "frame \(i)")
            if !baseline.isEmpty { compared += 1 }
        }
        #expect(compared > 0)
    }

    @Test(arguments: [Float(1), 1.8125], [0, 1, 2, 3])
    func foldAndNextRowShareTheSamePhysicalEdge(scale: Float, style: Int) throws {
        let detail: Float = scale == 1 ? 64 : 83
        let hz = scale == 1 ? 60.0 : 120.0
        let feather: Float = style & 1 == 0 ? 0 : 16
        let rounded = style & 2 != 0
        let rt = Runtime(state: false, viewport: Vec2(400, 600), pixelScale: scale) { open, _ in
            func line(_ label: String, _ color: Color) -> El<Bool> {
                row().h(28).centerY().child(text(label).font(TextStyle(size: 13, weight: 440).lh(16)).color(color))
            }
            var group: El<Bool> = col().wFull().child(line("Above", .srgb(1, 0, 0)))
            if open {
                group.pushChild(col().key("detail").h(detail).child(el().h(detail - 28))
                    .child(line("edit abcdefghijklmnopqrstuv", .srgb(1, 0, 0)).key("tool")))
            }
            var fold: El<Bool> = col().key("change").wFull().bg(.srgb(0, 1, 0)).child(group)
                .foldGlide(Spring(duration: 0.20, bounce: 0)).foldFeather(feather)
            if rounded { fold = fold.clipRounded(8) }
            let rows: El<Bool> = col().key("rows").wFull()
                .growth(GrowthSpec(spring: Spring(duration: 0.32, bounce: 0))).instantEntrances()
                .child(el().h(1600)).child(fold)
                .child(col().key("held").wFull().child(line("Held", .srgb(0, 0, 1)).key("title")))
                .child(el().h(68))
            return col().key("v").sizeFull().scrollY(stickBottom: true).child(rows)
        }
        func stationary(_ instances: [RenderInstance]) -> [SIMD4<Float>] {
            instances.filter { $0.params.y == KIND_GLYPH && $0.fill.z > 0.5 && $0.fill.x < 0.1 }.map(\.rect)
        }
        rt.setSystemReducedMotion(false)
        _ = rt.renderFrame(at: 0)
        for f in 1..<100 { _ = rt.renderFrame(at: Double(f) / 60) }
        var now = 100.0 / 60
        let original = stationary(rt.renderFrame(at: now).instances)
        try #require(original.count == 4)
        let edge = (try #require(rt.element(byKey: "held")).rect[1] * scale).rounded()
        var sawFractionalTop = false, sawClippedDetail = false, sawFeather = false, sawInterior = false
        for open in [true, false] {
            rt.update { state, tx in state = open; tx.animated() }
            let target: Float = open ? detail + 28 : 28
            for f in 0..<75 {
                if f > 0 { now += 1 / hz }
                let instances = rt.renderFrame(at: now).instances
                let position = try #require(rt.element(byKey: "change")).rect
                let moving = abs(position[3] - target) > 1e-3
                let top = position[1] * scale
                if abs(top - top.rounded()) > 1e-3 { sawFractionalTop = true }
                try #require(stationary(instances) == original, "frame \(f), open \(open)")
                let bg = try #require(instances.first { $0.params.y == KIND_RECT && $0.fill.y > 0.5 && $0.fill.x < 0.1 })
                try #require(bg.rect.y + bg.rect.w <= edge + 1e-4, "background crossed edge on frame \(f)")
                try #require(bg.rect.w >= position[3] * scale - 1.5)
                var layers: [Float] = []
                for item in instances {
                    if item.params.y == KIND_LAYER {
                        layers.append(item.clip.w)
                        if unpackFade(item.fade).width.w > 0 { sawFeather = true }
                    } else if item.params.y == KIND_LAYER_END {
                        _ = layers.popLast()
                    } else if item.params.y == KIND_GLYPH && item.fill.x > 0.5 && item.fill.z < 0.1 {
                        let clip = layers.reduce(item.clip.w, min)
                        let bottom = item.rect.y + item.rect.w
                        try #require(min(bottom, clip) <= edge, "fold text crossed edge on frame \(f)")
                        if moving && clip < 1e5 {
                            try #require(clip <= edge)
                            if bottom > edge { sawClippedDetail = true }
                        }
                        if bottom < top + 28 * scale + 2 {
                            try #require(bottom <= clip)
                            sawInterior = true
                        }
                        if unpackFade(item.fade).width.w > 0 { sawFeather = true }
                    }
                }
            }
        }
        #expect(sawInterior && sawFractionalTop)
        if style == 0 { #expect(sawClippedDetail) }
        if feather > 0 { #expect(sawFeather) }
    }
}
