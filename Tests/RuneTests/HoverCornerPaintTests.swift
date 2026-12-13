import RuneMotion
import Testing
@testable import Rune

@Suite("Hover corner paint", .serialized)
struct HoverCornerPaintTests {
    private func box(_ frame: RenderFrame, x: Float, y: Float) throws -> RenderInstance {
        try #require(frame.instances.first {
            $0.params.y == KIND_RECT && $0.rect.x == x && $0.rect.y == y
        })
    }

    private func snapshotCorners(_ rt: Runtime<Int>, at t: Double) -> [SIMD4<Float>] {
        rt.frameSnapshot(at: t).snapshot.commands.compactMap { command in
            switch command {
            case .fill(let fill) where fill.key == "button": return fill.shape.radii
            case .border(let border) where border.shape.rect.x == 10 && border.shape.rect.y == 10:
                return border.shape.radii
            default: return nil
            }
        }
    }

    @Test func hoverChangesFillBorderAndShadowPaintWithoutRelayoutOrChangingHits() throws {
        let rt = Runtime(state: 0, viewport: Vec2(360, 200), pixelScale: 1) { _, _ in
            let button: El<Int> = el().key("button").absolute(x: 10, y: 10).size(100, 40)
                .rounded(0).bg(.white).border(2, .black).hoverRadius(12).hoverMotion(.instant, .instant)
                .onClick { clicks, tx in clicks += 1; tx.liveOnly() }
            let square: El<Int> = el().key("square").absolute(x: 10, y: 70).size(100, 40)
                .rounded(10).bg(.white).border(1, .black).hoverRadius(0).hoverMotion(.instant, .instant)
            let continuous: El<Int> = el().key("continuous").absolute(x: 130, y: 10).size(80, 40)
                .corners(8, 0, 0, 8).continuousCorners().bg(.white)
                .hoverRadius(14).hoverMotion(.instant, .instant)
            let shadow: El<Int> = el().key("shadow").absolute(x: 130, y: 70).size(100, 50)
                .rounded(2).bg(.white.alpha(0.5)).border(2, .black)
                .shadow(Shadow(y: 4, blur: 8, color: .black.alpha(0.25)))
                .shadow(Shadow(y: 2, blur: 4, color: .black.alpha(0.25), inset: true))
                .hoverRadius(14).hoverMotion(.instant, .instant)
            return col().sizeFull().children([button, square, continuous, shadow])
        }
        let first = rt.renderFrame(at: 0)
        let commits = rt.commitCount
        let start = try #require(rt.element(byKey: "button"))
        #expect(try box(first, x: 10, y: 10).radii == .zero)
        #expect(try box(first, x: 10, y: 70).radii == SIMD4(repeating: 10))
        #expect(try box(first, x: 130, y: 10).radii == SIMD4(-8, 0, 0, -8))
        #expect(rt.observePointer(at: Vec2(50, 30), at: 0.01))
        #expect(!rt.observePointer(at: Vec2(60, 30), at: 0.02))
        let hover = rt.renderFrame(at: 0.03)
        let rounded = SIMD4<Float>(repeating: 12)
        #expect(try box(hover, x: 10, y: 10).radii == rounded)
        #expect(rt.element(byKey: "button")?.rect == start.rect)
        let paint = rt.paints()[.init(path: start.path, exiting: false)]
        #expect(paint?.sizes[MotionGatePaint.sRadius] == 12)
        #expect(snapshotCorners(rt, at: 0.03) == [rounded, rounded])
        rt.pointerDown(at: Vec2(11, 11), at: 0.04)
        rt.pointerUp(at: Vec2(11, 11), at: 0.05)
        #expect(rt.state == 1)
        #expect(rt.observePointer(at: Vec2(340, 180), at: 0.06))
        _ = rt.renderFrame(at: 0.07)
        #expect(snapshotCorners(rt, at: 0.07) == [.zero, .zero])
        rt.pointerMove(to: Vec2(50, 90), at: 0.08)
        let squared = rt.renderFrame(at: 0.09)
        #expect(try box(squared, x: 10, y: 70).radii == .zero)
        rt.pointerMove(to: Vec2(170, 30), at: 0.10)
        let curved = rt.renderFrame(at: 0.11)
        #expect(try box(curved, x: 10, y: 70).radii == SIMD4(repeating: 10))
        #expect(try box(curved, x: 130, y: 10).radii == SIMD4(repeating: -14))
        rt.pointerMove(to: Vec2(170, 95), at: 0.12)
        let raised = rt.renderFrame(at: 0.13)
        #expect(try box(raised, x: 130, y: 10).radii == SIMD4(-8, 0, 0, -8))
        rt.pointerMove(to: Vec2(340, 180), at: 0.14)
        let last = rt.renderFrame(at: 0.15)
        for (frame, radius) in [(first, Float(2)), (raised, 14), (last, 2)] {
            let outer = try #require(frame.instances.first { $0.params.y == KIND_SHADOW })
            let inset = try #require(frame.instances.first { $0.params.y == KIND_INSET })
            #expect(outer.radii == SIMD4(repeating: radius))
            #expect(inset.radii == SIMD4(repeating: radius - 2))
        }
        #expect(rt.commitCount == commits)
    }

    @Test func explicitChildClipsStayFixedDuringHover() throws {
        let rt = Runtime(state: (), viewport: Vec2(360, 100), pixelScale: 1) { _, _ in
            col().key("group").sizeFull().hoverGroup().hoverMotion(.instant, .instant)
                .child(el().key("round").absolute(x: 10, y: 10).size(100, 60).bg(.white)
                    .rounded(4).clipRounded(4).hoverRadius(16).hoverMotion(.instant, .instant)
                    .child(el().key("child").size(100, 60).bg(.black)))
                .child(el().key("rect").absolute(x: 130, y: 10).size(100, 60).bg(.white)
                    .rounded(0).clipSoft(0).groupRadius(14)
                    .child(el().key("sibling").size(100, 60).bg(.black)))
        }
        let first = rt.renderFrame(at: 0)
        rt.pointerMove(to: Vec2(25, 35), at: 0.1)
        let lit = rt.renderFrame(at: 0.11)
        for x in [Float(10), 130] {
            func pair(_ frame: RenderFrame) -> [RenderInstance] {
                frame.instances.filter { $0.params.y == KIND_RECT && $0.rect.x == x && $0.rect.z == 100 }
            }
            let a = pair(first), b = pair(lit)
            try #require(a.count == 2 && b.count == 2)
            #expect(a[0].radii == SIMD4(repeating: x == 10 ? 4 : 0))
            #expect(b[0].radii == SIMD4(repeating: x == 10 ? 16 : 14))
            #expect(unpackClipRadii(b[1].fade.w) == SIMD4(repeating: x == 10 ? 4 : 0))
            #expect(a[1].fade == b[1].fade && a[1].clip == b[1].clip)
        }
    }

    @Test func cacheTracksPointerAndKeyboardGroupRadius() throws {
        func scene(_ copies: Bool) -> Runtime<Void> {
            let rt = Runtime(state: (), viewport: Vec2(300, 120), pixelScale: 1) { _, _ in
                let group: El<Void> = row().key("group").absolute(x: 0, y: 0).size(220, 48)
                    .cache().hoverGroupPointer().hoverMotion(.instant, .instant)
                    .child(el().key("button").size(100, 48).bg(.white).focusable(true)
                        .hoverRadius(12).hoverMotion(.instant, .instant).onClick { _, tx in tx.liveOnly() })
                    .child(el().key("badge").size(100, 48).bg(.white).groupRadius(10).groupFocusWithin("group"))
                return col().sizeFull().child(group)
                    .child(el().key("sidebar").absolute(x: 240, y: 0).size(40, 48).bg(.white))
                    .child(el().key("outside").absolute(x: 0, y: 70).size(60, 24)
                        .focusable(true).onClick { _, tx in tx.liveOnly() })
            }
            rt.setPaintKeepStrict(true)
            rt.setPaintKeepCopies(copies)
            return rt
        }
        let copy = scene(true), fresh = scene(false)
        var rest: UInt64?
        for i in 0...4 {
            let now = Double(i) / 10
            for rt in [copy, fresh] {
                switch i {
                case 1: rt.pointerMove(to: Vec2(40, 20), at: now)
                case 2: rt.pointerMove(to: Vec2(280, 90), at: now)
                case 3, 4: _ = rt.keyDown(KeyEvent(key: .tab), at: now)
                default: break
                }
            }
            fresh.paintCommands = nil
            let frame = copy.renderFrame(at: now)
            let expected = fresh.renderFrame(at: now)
            let equal = frame.instances == expected.instances && frame.marks == expected.marks
            #expect(equal)
            #expect(copy.paintKeepMismatches == 0)
            let group = try #require(copy.flatNodes.first { $0.key == "group" })
            let signature = try #require(copy.elSliceRenderState.nodeCaches[group.nodeId]?.signature)
            if i == 0 { rest = signature }
            #expect((signature == rest) == (i == 0 || i == 2 || i == 4))
            let badge = try box(frame, x: 100, y: 0)
            #expect(badge.radii == SIMD4(repeating: i == 1 || i == 3 ? 10 : 0))
        }
    }
}
