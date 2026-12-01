import Foundation
import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Upstream Sync 3086 Runtime, El, Selection & Paint Parity Tests")
struct Sync3086RuntimePaintTests {

    private static let monoSpinnerIcon = SVGIcon(
        viewBox: 16,
        paths: ["M 8 2 A 6 6 0 1 1 2 8"],
        strokeWidth: 2
    )

    private static let smilAnimatedIcon = SVGIcon(
        viewBox: 16,
        body: """
        <circle cx="8" cy="8" r="4" fill="currentColor">
          <animate attributeName="opacity" values="0.2;1;0.2" dur="1s" repeatCount="indefinite" />
        </circle>
        """
    )

    private static func makeCycle(period: Float = 1.0, fps: Float = 10.0) -> Cycle {
        Cycle(
            period: period,
            stops: [
                (fraction: 0.0, opacity: 0.3),
                (fraction: 0.5, opacity: 1.0),
                (fraction: 1.0, opacity: 0.3),
            ],
            fps: fps
        )
    }

    private static var primaryMods: Mods {
        KeyPlatform.current == .mac ? Mods(cmd: true) : Mods(ctrl: true)
    }

    // MARK: - 1. CaretBlink State Machine & Runtime Integration (7c3ebc0fd)

    @Test("CaretBlinkMachine cycles on/off, resets on activity/target change, and idles solid at 60s")
    func caretBlinkMachineUnit() {
        var m = CaretBlinkMachine()
        let timing = CaretBlinkTiming(on: 0.5, off: 0.5)
        let targetA = CaretFingerprint(node: NodeId(1), anchor: 3, focus: 3, upstream: false, textLen: 5, aroundHash: 11, extraHash: 0)
        let targetB = CaretFingerprint(node: NodeId(2), anchor: 0, focus: 0, upstream: false, textLen: 0, aroundHash: 0, extraHash: 0)

        // Initial active target is visible and schedules off transition at +0.5s.
        let eff0 = m.step(.observe(target: targetA, timing: timing, now: 1.0))
        #expect(m.isVisible)
        #expect(eff0 == [.wakeAt(1.5)])
        guard case .visible(_, _, let attempt0, _) = m.phase else {
            Issue.record("expected .visible phase")
            return
        }

        // Advance to 1.5s -> hides caret and schedules next on at 2.0s.
        let eff1 = m.step(.tick(attempt: attempt0, now: 1.5, timing: timing))
        #expect(!m.isVisible)
        #expect(eff1 == [.wakeAt(2.0)])
        guard case .hidden(_, _, let attempt1, _) = m.phase else {
            Issue.record("expected .hidden phase")
            return
        }

        // Stale attempt is ignored.
        let effStale = m.step(.tick(attempt: attempt0, now: 2.5, timing: timing))
        #expect(!m.isVisible)
        #expect(effStale.isEmpty)

        // Activity resets immediately to solid visible (on next observe restarts full on-phase).
        _ = m.step(.activity)
        #expect(m.isVisible)
        let effAct = m.step(.observe(target: targetA, timing: timing, now: 1.8))
        #expect(m.isVisible)
        if case .wakeAt(let due) = effAct.first {
            #expect(abs(due - 2.3) < 1e-6)
        } else {
            Issue.record("expected .wakeAt after activity")
        }

        // Target change restarts visible phase from hidden.
        guard case .visible(_, _, let attempt2, _) = m.phase else {
            Issue.record("expected .visible")
            return
        }
        _ = m.step(.tick(attempt: attempt2, now: 2.3, timing: timing))
        #expect(!m.isVisible)
        let effTarget = m.step(.observe(target: targetB, timing: timing, now: 2.4))
        #expect(m.isVisible)
        if case .wakeAt(let due) = effTarget.first {
            #expect(abs(due - 2.9) < 1e-6)
        } else {
            Issue.record("expected .wakeAt on target change")
        }

        // Crossing 60s idle timeout rests solid with zero wakes.
        guard case .visible(_, _, let attempt3, _) = m.phase else {
            Issue.record("expected .visible before idle")
            return
        }
        let effIdle = m.step(.tick(attempt: attempt3, now: 63.0, timing: timing))
        #expect(m.isVisible)
        #expect(effIdle.isEmpty)
        #expect(m.phase == .resting(target: targetB))

        // Deactivate resets to inactive solid with no wake.
        let effOff = m.step(.deactivate)
        #expect(m.isVisible)
        #expect(effOff.isEmpty)
        #expect(m.phase == .inactive)
        _ = attempt1
    }

    @Test("Runtime caret blink stays solid headless, blinks on window focus without commits, and honors caretBlink(false)")
    func runtimeCaretBlinkIntegration() {
        struct S {
            var edit = TextEdit("hello")
            var allowBlink = true
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(320, 120)) { s, _ in
            el().size(320, 120).children([
                textInput(key: "in", \S.edit)
                    .size(200, 32)
                    .autofocus(true)
                    .caretBlink(s.allowBlink)
                    .caretColor(Color(r: 1, g: 0, b: 0)),
            ])
        }
        rt.setSystemCaretBlink((0.5, 0.5))
        _ = rt.renderFrame(at: 0.0)
        // Headless runtime without explicit window focus stays solid with zero blink wakes.
        #expect(rt.caretBlinkMachine.isVisible)
        #expect(rt.caretBlinkWakeDeadline() == nil)

        // Explicit window focus arms blink; subsequent blink transitions repaint without view commits.
        rt.dispatchFocus(true, at: 0.0)
        _ = rt.renderFrame(at: 0.0)
        let commitsBefore = rt.viewCommitCount
        #expect(rt.caretBlinkMachine.isVisible)
        #expect(rt.caretBlinkWakeDeadline() != nil)

        let wake = rt.caretBlinkWakeDeadline()!
        _ = rt.renderFrame(at: wake + 0.01)
        #expect(!rt.caretBlinkMachine.isVisible)
        #expect(rt.viewCommitCount == commitsBefore)
        // Caret/IME geometry remains reported even while the caret is in its hidden half-cycle.
        #expect(rt.focusedCaretInfo(in: rt.flatNodes) != nil)

        // Typing restarts solid visibility immediately.
        _ = rt.keyDown(KeyEvent(key: .text("x")), at: wake + 0.05)
        _ = rt.renderFrame(at: wake + 0.05)
        #expect(rt.caretBlinkMachine.isVisible)

        // `caretBlink(false)` stops blinking and clears wake deadline.
        rt.update(at: wake + 0.1) { s, _ in s.allowBlink = false }
        _ = rt.renderFrame(at: wake + 0.1)
        #expect(rt.caretBlinkMachine.isVisible)
        #expect(rt.caretBlinkWakeDeadline() == nil)

        // `setSystemCaretBlink(nil)` also disables blinking.
        rt.update(at: wake + 0.2) { s, _ in s.allowBlink = true }
        rt.setSystemCaretBlink(nil)
        _ = rt.renderFrame(at: wake + 0.2)
        #expect(rt.caretBlinkMachine.isVisible)
        #expect(rt.caretBlinkWakeDeadline() == nil)
    }

    // MARK: - 2. SnapPhase & PixelSnap Fractional Scale Stability (af40644a8)

    @Test("SnapPhase cancels reflow phase drift at fractional scale, preserves pure scroll, and resets on scale/conceal")
    func snapPhaseMachine() {
        #expect(abs(SnapPhase.wrapPhasePx(1.25) - 0.25) < 1e-5)
        #expect(abs(SnapPhase.wrapPhasePx(-0.25) - (-0.25)) < 1e-5)
        #expect(abs(SnapPhase.wrapPhasePx(0.75) - (-0.25)) < 1e-5)

        var phase: SnapPhase = .unseen
        let scale: Float = 1.5
        let tailNode = NodeId(99)

        // First paint seeds baseline with zero phase shift.
        let p0 = phase.step(.paint(
            commitGen: 1,
            drawn: 200.0,
            pinned: true,
            tail: (tailNode, 500.0),
            tailSettled: true,
            virtualBefore: 0.0,
            scale: scale
        ))
        #expect(abs(p0) < 1e-6)

        // Reflow on commit 2 shifts pinned tail and drawn offset by +10.33334 pt -> fractional 0.5 px phase.
        let p1 = phase.step(.paint(
            commitGen: 2,
            drawn: 210.33334,
            pinned: true,
            tail: (tailNode, 510.33334),
            tailSettled: true,
            virtualBefore: 0.0,
            scale: scale
        ))
        #expect(abs(abs(p1) - 0.5) < 0.05)

        // Pure user scroll without commit/anchor change preserves existing phase.
        let p2 = phase.step(.still(drawn: 225.0))
        #expect(abs(p2 - p1) < 1e-5)

        // AnchorShift event records virtual keep compensation (`+0.33334 pt` -> `+0.5 px`).
        _ = phase.step(.anchorShift(0.33334))
        let p3 = phase.step(.paint(
            commitGen: 3,
            drawn: 225.33334,
            pinned: true,
            tail: (tailNode, 510.33334),
            tailSettled: true,
            virtualBefore: 0.0,
            scale: scale
        ))
        #expect(abs(p3) < 0.05)

        // Scale change resets accumulated phase back to 0.
        let pScale = phase.step(.paint(
            commitGen: 4,
            drawn: 225.33334,
            pinned: true,
            tail: (tailNode, 510.33334),
            tailSettled: true,
            virtualBefore: 0.0,
            scale: 2.0
        ))
        #expect(abs(pScale) < 1e-6)

        let pConceal = phase.step(.concealed)
        #expect(abs(pConceal) < 1e-6)
        #expect(phase.needsSample(commitGen: 5, pinned: true, scale: 2.0))

        // `PixelSnap.Inherit.rigidPixels(scale:)` folds `snapPhasePx` into Y and clears it on `placeAtAnchor()`.
        var inh = PixelSnap.Inherit()
        inh.rigid = SIMD2<Float>(2.0, 4.0)
        inh.snapPhasePx = 0.375
        let rp = inh.rigidPixels(scale: 2.0)
        #expect(abs(rp.x - 4.0) < 1e-5)
        #expect(abs(rp.y - 8.375) < 1e-5)
        inh.placeAtAnchor()
        #expect(inh.snapPhasePx == 0)
    }

    // MARK: - 3. PaintKeep Shift Fold, Soft-Edge Reuse, Reach & Modal Scope (b5aa2ce22, f3713f11d, 0657fdad8)

    @Test("PaintKeep folds copied subtrees into parent, permits soft-edge scroll shifts without rounded masks, shifts geometry, and computes reach/modal scope")
    func paintKeepShiftAndFold() {
        var keep = PaintKeep()
        keep.recs = [
            PaintRec(id: NodeId(0), keep: true),
            PaintRec(id: NodeId(1), keep: true),
            PaintRec(id: NodeId(2), keep: true),
        ]
        keep.shift = [
            ShiftRec(),
            ShiftRec(
                inhBase: 77,
                origin: SIMD4(0, 0, 0, 0),
                bounds: SIMD4(0, 0, 50, 30),
                cull: SIMD4(0, 0, 50, 30),
                flags: [.anySeen, .shiftVis, .shiftOff]
            ),
            ShiftRec(
                inhBase: 77,
                origin: SIMD4(10, 20, 10, 20),
                bounds: SIMD4(40, 60, 140, 110),
                cull: SIMD4(40, 60, 140, 110),
                flags: [.anySeen, .shiftVis, .innerClip]
            ),
        ]

        // Fold copied subtree 2 into parent 1 (b5aa2ce22).
        PaintKeep.foldIntoParent(
            parentHasClip: false,
            recs: &keep.recs,
            shift: &keep.shift,
            child: 2,
            parent: 1
        )
        #expect(keep.shift[1].bounds == SIMD4(0, 0, 140, 110))
        #expect(keep.shift[1].flags.contains(.innerClip))
        #expect(keep.recs[1].keep)

        // Plan shift allows `groupRectMoved` + `innerClip` + soft-edge fade when no rounded mask (`f3713f11d`).
        let outerClip = SIMD4<Float>(0, 0, 400, 300)
        let oldGroupRect = SIMD4<Float>(10, 20, 110, 80)
        let ddy: Float = 15.0
        let newGroupRect = SIMD4<Float>(10, 20 + ddy, 110, 80 + ddy)
        let inh = ShiftInheritState(
            dx: 10,
            dy: 20 + ddy,
            rigid: SIMD2(10, 20 + ddy),
            snapPhasePx: 0,
            clip: outerClip,
            paintClip: outerClip,
            groupRect: newGroupRect,
            paintFadeExtent: SIMD4(0, 10, 0, 10),
            paintFadeOrigin: SIMD4(0, 0, 400, 300),
            roundedMask: nil,
            scale: 1.0,
            viewport: outerClip
        )
        let inhFull = PaintKeep.inhKeyFromBase(base: 77, origin: SIMD4(10, 35, 10, 35), groupRect: newGroupRect)
        let plan = PaintKeep.planShift(
            rec: keep.recs[2],
            sr: keep.shift[2],
            oldGroupRect: oldGroupRect,
            inh: inh,
            inhBase: 77,
            inhFull: inhFull,
            pixelScale: 2.0
        )
        #expect(plan != nil)
        #expect(plan?.groupRectMoved == true)
        #expect(abs((plan?.shiftY ?? 0) - 30.0) < 1e-4)

        // Rounded mask with `.innerClip` is rejected.
        var roundedInh = inh
        roundedInh.roundedMask = (rect: outerClip, radii: SIMD4(8, 8, 8, 8))
        let rejected = PaintKeep.planShift(
            rec: keep.recs[2],
            sr: keep.shift[2],
            oldGroupRect: oldGroupRect,
            inh: roundedInh,
            inhBase: 77,
            inhFull: inhFull,
            pixelScale: 2.0
        )
        #expect(rejected == nil)

        // `shiftInstance` shifts rect, segment endpoints, triangle vertices, and inner clip while keeping outer clip.
        var rectInst = RenderInstance(
            rect: SIMD4(40, 60, 80, 40),
            radii: .zero,
            fill: SIMD4(1, 1, 1, 1),
            border: .zero,
            params: SIMD4(0, KIND_RECT, 0, 1),
            uv: .zero,
            clip: SIMD4(0, 45, 400, 250),
            fade: .zero
        )
        PaintKeep.shiftInstance(&rectInst, plan: plan!)
        #expect(rectInst.rect == SIMD4(40, 90, 80, 40))
        #expect(rectInst.clip == SIMD4(0, 75, 400, 280))

        var segInst = RenderInstance(
            rect: SIMD4(10, 20, 30, 10),
            radii: SIMD4(10, 20, 40, 30),
            fill: SIMD4(1, 1, 1, 1),
            border: .zero,
            params: SIMD4(1, KIND_SEGMENT, 0, 1),
            uv: .zero,
            clip: outerClip,
            fade: .zero
        )
        PaintKeep.shiftInstance(&segInst, plan: plan!)
        #expect(segInst.radii == SIMD4(10, 50, 40, 60))

        // `reach` accounts for shadow blur and rotated glyphs.
        let shadowInst = RenderInstance(
            rect: SIMD4(20, 20, 40, 40),
            radii: .zero,
            fill: SIMD4(0, 0, 0, 0.5),
            border: .zero,
            params: SIMD4(0, KIND_SHADOW, 10, 1),
            uv: .zero,
            clip: outerClip,
            fade: .zero
        )
        let shadowBounds = PaintKeep.reach(shadowInst)
        #expect(shadowBounds.x < 20 && shadowBounds.z > 60)

        let rotGlyph = RenderInstance(
            rect: SIMD4(50, 50, 20, 20),
            radii: .zero,
            fill: SIMD4(1, 1, 1, 1),
            border: .zero,
            params: SIMD4(Float.pi / 4, KIND_GLYPH, 0, 1),
            uv: .zero,
            clip: outerClip,
            fade: .zero
        )
        let rotBounds = PaintKeep.reach(rotGlyph)
        #expect(rotBounds.x < 50 && rotBounds.z > 70)

        // Modal scope key changes when modal path/member count changes.
        let k0 = PaintKeep.computeModalScopeKey(activeModalPath: nil, memberCount: 0)
        let k1 = PaintKeep.computeModalScopeKey(activeModalPath: "root/dialog", memberCount: 3)
        let k2 = PaintKeep.computeModalScopeKey(activeModalPath: "root/menu", memberCount: 4)
        #expect(k0 != k1 && k1 != k2 && k0 != k2)

        // Rest-shrink helper (`0657fdad8`).
        var scratch = [Int](repeating: 1, count: 600)
        PaintKeep.shrinkClear(&scratch, maxCapacity: 64)
        #expect(scratch.isEmpty)
        #expect(scratch.capacity <= 64)
    }

    // MARK: - 4. `loopStep` Arc: Rotation Icons, Animated SVG Icons, Layer Folds & Motion Refusal

    @Test("loopStep steps LoopSpec.rotation icon leaf without full paint and preserves quad/UV across turn==0 wrap")
    func loopStepRotationIconLeaf() {
        struct S {}
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 120)) { _, _ in
            el().size(200, 120).children([
                icon(Self.monoSpinnerIcon, size: 16)
                    .key("spin")
                    .size(24, 24)
                    .color(Color(r: 1, g: 1, b: 1))
                    .looping(.rotation(period: 1.0)),
            ])
        }
        var frame = rt.renderFrame(at: 0.0)
        let paints0 = rt.paintCount
        let info = rt.cyclePaintInfo()
        #expect(info.indices.count == 1)
        let idx = Int(info.indices[0])
        let initialRect = frame.instances[idx].rect
        let initialUV = frame.instances[idx].uv
        #expect(frame.instances[idx].params.y == KIND_GLYPH)

        // Step quarter turn via loopStep -> no full paint!
        let r1 = rt.loopStep(frame: &frame, dt: 0.25, serial: info.paint, commit: rt.viewCommitCount)
        switch r1 {
        case .success(let patched):
            #expect(patched == [UInt32(idx)])
        case .failure(let err):
            Issue.record("loopStep unexpectedly refused: \(err)")
        }
        #expect(rt.paintCount == paints0)
        #expect(abs(frame.instances[idx].params.x - Float.pi * 0.5) < 0.05)
        #expect(frame.instances[idx].rect == initialRect)
        #expect(frame.instances[idx].uv == initialUV)

        // Step full period wrap back through turn == 0 -> quad and UV remain identical.
        let r2 = rt.loopStep(frame: &frame, dt: 0.75, serial: info.paint, commit: rt.viewCommitCount)
        if case .failure(let err) = r2 {
            Issue.record("loopStep wrap unexpectedly refused: \(err)")
        }
        #expect(rt.paintCount == paints0)
        #expect(frame.instances[idx].rect == initialRect)
        #expect(frame.instances[idx].uv == initialUV)
    }

    @Test("loopStep steps animated SVG icon beside an opacity cycle loop")
    func loopStepAnimatedIconBesideCycle() {
        struct S {}
        let rt = Runtime<S>(state: S(), viewport: Vec2(240, 120)) { _, _ in
            el().size(240, 120).children([
                el().key("dot")
                    .size(12, 12)
                    .bg(Color(r: 0.2, g: 0.7, b: 1.0))
                    .a11yHidden()
                    .looping(.cycle(Self.makeCycle())),
                icon(Self.smilAnimatedIcon, size: 16)
                    .key("anim-ic")
                    .size(20, 20)
                    .color(Color(r: 1, g: 1, b: 1)),
            ])
        }
        var frame = rt.renderFrame(at: 0.0)
        let paints0 = rt.paintCount
        let info = rt.cyclePaintInfo()
        #expect(info.indices.count == 2)

        let res = rt.loopStep(frame: &frame, dt: 0.1, serial: info.paint, commit: rt.viewCommitCount)
        switch res {
        case .success(let patched):
            #expect(!patched.isEmpty)
        case .failure(let err):
            Issue.record("loopStep with animated icon beside cycle refused: \(err)")
        }
        #expect(rt.paintCount == paints0)
    }

    @Test("loopStep follows end_layer fold for opacity-cycle and rotation slots inside a faded single-primitive layer")
    func loopStepFoldedLayerSlots() {
        struct S {}
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 120)) { _, _ in
            el().size(200, 120).children([
                // Single-primitive faded parent opens a layer that foldEndLayer folds onto the child dot!
                el().key("wrap-cycle").size(20, 20).opacity(0.5).children([
                    el().key("dot")
                        .size(12, 12)
                        .bg(Color(r: 1, g: 0, b: 0))
                        .a11yHidden()
                        .looping(.cycle(Self.makeCycle())),
                ]),
                el().key("wrap-rot").size(24, 24).opacity(0.8).children([
                    icon(Self.monoSpinnerIcon, size: 16)
                        .key("spin")
                        .size(20, 20)
                        .color(Color(r: 1, g: 1, b: 1))
                        .looping(.rotation(period: 1.0)),
                ]),
            ])
        }
        var frame = rt.renderFrame(at: 0.0)
        let info = rt.cyclePaintInfo()
        #expect(info.indices.count == 2)

        let res = rt.loopStep(frame: &frame, dt: 0.5, serial: info.paint, commit: rt.viewCommitCount)
        switch res {
        case .success(let patched):
            #expect(patched.count == 2)
            // At t = 0.5, cycle opacity is 1.0, scaled by folded ancestor opacity 0.5 -> alpha ~ 0.5!
            let dotSlot = rt.cyclePaint.slots[0]
            #expect(abs(frame.instances[dotSlot.index].fill.w - 0.5) < 0.05)
        case .failure(let err):
            Issue.record("loopStep on folded layers refused: \(err)")
        }
    }

    @Test("loopStep refuses with 'motion: a track' while a build-started motion track is running")
    func loopStepRefusesRunningMotionTrack() {
        struct S { var moved = false }
        let rt = Runtime<S>(state: S(), viewport: Vec2(240, 120)) { s, _ in
            el().size(240, 120).children([
                icon(Self.monoSpinnerIcon, size: 16)
                    .key("spin")
                    .size(24, 24)
                    .color(Color(r: 1, g: 1, b: 1))
                    .looping(.rotation(period: 1.0)),
                el().key("box")
                    .size(s.moved ? 120 : 40, 30)
                    .bg(Color(r: 0.3, g: 0.3, b: 0.9))
                    .motion(.smooth),
            ])
        }
        _ = rt.renderFrame(at: 0.0)
        rt.update(at: 0.016) { s, _ in s.moved = true }
        var frame = rt.renderFrame(at: 0.016)
        let info = rt.cyclePaintInfo()
        let res = rt.loopStep(frame: &frame, dt: 0.016, serial: info.paint, commit: rt.viewCommitCount)
        switch res {
        case .success:
            Issue.record("loopStep must refuse while motion track is running")
        case .failure(let err):
            #expect(err.reason == "motion: a track")
        }
    }

    // MARK: - 5. El / Cx / Tx / Live / App APIs

    @Test("El.caretColor is independent of fieldSelectionColor")
    func caretColorAndSelectionColor() {
        let field: El<Int> = El<Int>()
            .color(Color(r: 0.2, g: 0.4, b: 0.8))
            .caretColor(Color(r: 1.0, g: 0.1, b: 0.1))
        let fg = Color(r: 0.9, g: 0.9, b: 0.9)
        #expect(field.fieldCaretColor(foreground: fg) == Color(r: 1.0, g: 0.1, b: 0.1))
        #expect(field.fieldSelectionColor(foreground: fg, active: true) == Color(r: 0.2, g: 0.4, b: 0.8).alpha(0.2))
    }

    @Test("Live.setWithVelocity drives a spring track with initial velocity")
    func liveSetWithVelocity() {
        struct S { var live = Live<Vec2>(.zero) }
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 100)) { s, _ in
            el().key("box")
                .size(40, 40)
                .bg(Color(r: 0.5, g: 0.5, b: 0.5))
                .liveOffset(Binding(live: s.live, spring: .snappy))
        }
        _ = rt.renderFrame(at: 0.0)
        #expect(rt.state.live.setWithVelocity(Vec2(100, 0), velocity: Vec2(2000, 0)))
        _ = rt.renderFrame(at: 0.016)
        let fastX = rt.elements().first(where: { $0.path.hasSuffix("box") })?.rect[0] ?? 0

        let rtZero = Runtime<S>(state: S(), viewport: Vec2(200, 100)) { s, _ in
            el().key("box")
                .size(40, 40)
                .bg(Color(r: 0.5, g: 0.5, b: 0.5))
                .liveOffset(Binding(live: s.live, spring: .snappy))
        }
        _ = rtZero.renderFrame(at: 0.0)
        _ = rtZero.state.live.set(Vec2(100, 0))
        _ = rtZero.renderFrame(at: 0.016)
        let zeroX = rtZero.elements().first(where: { $0.path.hasSuffix("box") })?.rect[0] ?? 0

        #expect(fastX > zeroX + 1.0)
    }

    @Test("Cx.tabIntoView, Cx.focusIntoPopovers, and Cx.optionTab are opt-in (false by default)")
    func cxOptInDefaultsAndBehavior() {
        var cx = Cx<Int>(viewport: Vec2(300, 200))
        #expect(!cx.tabIntoViewEnabled)
        #expect(!cx.focusIntoPopoversEnabled)
        #expect(!cx.optionTabEnabled)
        cx.tabIntoView(true)
        cx.focusIntoPopovers(true)
        cx.optionTab(true)
        #expect(cx.tabIntoViewEnabled)
        #expect(cx.focusIntoPopoversEnabled)
        #expect(cx.optionTabEnabled)

        // When focusIntoPopovers is enabled, keyboard-opened non-modal role(.dialog) with focusReturn focuses its child.
        struct PopS { var open = false }
        let rtOptOut = Runtime<PopS>(state: PopS(), viewport: Vec2(300, 200)) { s, _ in
            el().size(300, 200).children([
                el().key("trigger").size(80, 30).role(.button).focusable(true)
                    .onKey { st, ev, _ in
                        if ev.key == .enter { st.open = true; return true }
                        return false
                    },
                s.open ? el().key("pop").size(120, 80).role(.dialog).focusReturn("trigger").children([
                    el().key("inside").size(60, 24).focusable(true),
                ]) : el(),
            ])
        }
        _ = rtOptOut.renderFrame(at: 0.0)
        _ = rtOptOut.keyDown(KeyEvent(key: .tab), at: 0.005)
        _ = rtOptOut.renderFrame(at: 0.008)
        _ = rtOptOut.keyDown(KeyEvent(key: .enter), at: 0.01)
        _ = rtOptOut.renderFrame(at: 0.02)
        #expect(rtOptOut.state.open)
        #expect(rtOptOut.focusedPath?.hasSuffix("trigger") == true)

        let rtOptIn = Runtime<PopS>(state: PopS(), viewport: Vec2(300, 200)) { s, cx in
            cx.focusIntoPopovers(true)
            return el().size(300, 200).children([
                el().key("trigger").size(80, 30).role(.button).focusable(true)
                    .onKey { st, ev, _ in
                        if ev.key == .enter { st.open = true; return true }
                        return false
                    },
                s.open ? el().key("pop").size(120, 80).role(.dialog).focusReturn("trigger").children([
                    el().key("inside").size(60, 24).focusable(true),
                ]) : el(),
            ])
        }
        _ = rtOptIn.renderFrame(at: 0.0)
        _ = rtOptIn.keyDown(KeyEvent(key: .tab), at: 0.005)
        _ = rtOptIn.renderFrame(at: 0.008)
        _ = rtOptIn.keyDown(KeyEvent(key: .enter), at: 0.01)
        _ = rtOptIn.renderFrame(at: 0.02)
        #expect(rtOptIn.state.open)
        #expect(rtOptIn.focusedPath?.hasSuffix("inside") == true)
    }

    @Test("App.onKeyCapture runs before focused field and Tx.textFocused reports true only on editable field")
    func appOnKeyCaptureAndTextFocused() {
        struct S {
            var edit = TextEdit("")
            var capturedTextFocused: [Bool] = []
            var blockX = true
        }
        let app = App<S>(title: "Cap", size: Vec2(300, 120), state: S()) { _, _ in
            el().size(300, 120).children([
                textInput(key: "f", \S.edit).size(160, 30).autofocus(true),
                el().key("btn").size(60, 30).focusable(true),
            ])
        }
        .onKeyCapture { s, ev, tx in
            s.capturedTextFocused.append(tx.textFocused())
            if s.blockX && ev.key == .text("x") {
                return true
            }
            return false
        }

        let rt = app.makeRuntime()
        _ = rt.renderFrame(at: 0.0)
        _ = rt.keyDown(KeyEvent(key: .text("x")), at: 0.01)
        _ = rt.keyDown(KeyEvent(key: .text("a")), at: 0.02)
        #expect(rt.state.edit.text == "a")
        #expect(rt.state.capturedTextFocused == [true, true])

        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.03)
        _ = rt.renderFrame(at: 0.04)
        _ = rt.keyDown(KeyEvent(key: .text("z")), at: 0.05)
        #expect(rt.state.capturedTextFocused.last == false)
    }

    @Test("El.onEscape closes topmost popover regardless of focus and ignores key repeats")
    func elOnEscape() {
        struct S {
            var edit = TextEdit("abc")
            var open = true
            var escapeCount = 0
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 160)) { s, _ in
            el().size(300, 160).children([
                textInput(key: "f", \S.edit).size(140, 30).autofocus(true),
                s.open ? el().key("pop").size(100, 60).onEscape { st, _ in
                    st.escapeCount += 1
                    st.open = false
                } : el(),
            ])
        }
        _ = rt.renderFrame(at: 0.0)
        _ = rt.keyDown(KeyEvent(key: .escape), isRepeat: true, at: 0.01)
        #expect(rt.state.open)
        #expect(rt.state.escapeCount == 0)

        _ = rt.keyDown(KeyEvent(key: .escape), isRepeat: false, at: 0.02)
        #expect(!rt.state.open)
        #expect(rt.state.escapeCount == 1)
    }

    @Test("El.maxLen caps both typed input and clipboard paste")
    func elMaxLen() {
        struct S { var edit = TextEdit("") }
        let rt = Runtime<S>(state: S(), viewport: Vec2(240, 80)) { _, _ in
            el().size(240, 80).children([
                textInput(key: "f", \S.edit).size(200, 32).autofocus(true).maxLen(4),
            ])
        }
        _ = rt.renderFrame(at: 0.0)
        for (i, ch) in "abcdef".enumerated() {
            _ = rt.keyDown(KeyEvent(key: .text(String(ch))), at: 0.01 * Double(i + 1))
        }
        #expect(rt.state.edit.text == "abcd")

        // Paste also respects maxLen.
        rt.update(at: 0.1) { s, _ in s.edit.setText("xy") }
        _ = rt.renderFrame(at: 0.1)
        rt.paste(ClipboardContent("123456"), at: 0.11)
        #expect(rt.state.edit.text == "xy12")
    }

    @Test("El.instantEntrances snaps mount transitions while keeping exit transitions animated")
    func elInstantEntrances() {
        struct S { var shown = false }
        let rt = Runtime<S>(state: S(), viewport: Vec2(240, 120)) { s, _ in
            el().size(240, 120).instantEntrances(true).children(
                s.shown ? [
                    el().key("card")
                        .size(80, 40)
                        .bg(Color(r: 0.2, g: 0.8, b: 0.4))
                        .opacity(1.0)
                        .transition(Transition(insertion: .opacity(0), removal: .opacity(0))),
                ] : []
            )
        }
        _ = rt.renderFrame(at: 0.0)
        rt.update(at: 0.016) { s, _ in s.shown = true }
        _ = rt.renderFrame(at: 0.016)
        let cardOpacity = rt.elements().first(where: { $0.path.hasSuffix("card") })?.opacity ?? 0
        #expect(abs(cardOpacity - 1.0) < 0.01)

        // Removing still animates exit.
        rt.update(at: 0.032) { s, _ in s.shown = false }
        _ = rt.renderFrame(at: 0.032)
        #expect(rt.isAnimating)
    }

    @Test("El.gridColumns, El.gridPlace, El.rowSpan, and El.columnSpan wire layout and a11y spans")
    func gridTracksAndTableSpans() {
        struct S {}
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { _, _ in
            el().size(300, 200)
                .gridColumns([GridTrack.fixed(100), GridTrack.fr(1)])
                .children([
                    el().key("a").h(40).gridPlace(col: 0, cols: 2, row: 0, rows: 1).columnSpan(2).rowSpan(1),
                    el().key("b").h(40).gridPlace(col: 0, cols: 1, row: 1, rows: 1),
                    el().key("c").h(40).gridPlace(col: 1, cols: 1, row: 1, rows: 1),
                ])
        }
        _ = rt.renderFrame(at: 0.0)
        let a = rt.elements().first(where: { $0.path.hasSuffix("a") })
        let b = rt.elements().first(where: { $0.path.hasSuffix("b") })
        let c = rt.elements().first(where: { $0.path.hasSuffix("c") })
        #expect(a != nil && b != nil && c != nil)
        #expect(abs((a?.rect[2] ?? 0) - 300) < 1.0)
        #expect(abs((b?.rect[2] ?? 0) - 100) < 1.0)
        #expect(abs((c?.rect[0] ?? 0) - 100) < 1.0)
        #expect(abs((c?.rect[2] ?? 0) - 200) < 1.0)

        let spanEl: El<S> = El<S>().rowSpan(3).columnSpan(2)
        #expect((spanEl.runtimeExtra(El<S>.rowSpanExtraKey) as? Int) == 3)
        #expect((spanEl.runtimeExtra(El<S>.columnSpanExtraKey) as? Int) == 2)
    }

    @Test("El.textGeometry drives focusedCaretInfo and caret painting for custom-laid-out fields")
    func elTextGeometry() {
        struct S { var edit = TextEdit("hello") }
        let line = TextGeometryLine(
            range: 0..<5,
            rect: [0, 12, 50, 20],
            carets: [0, 10, 20, 30, 40, 50]
        )
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 120)) { _, _ in
            el().size(300, 120).children([
                textInput(key: "custom", \S.edit)
                    .size(200, 60)
                    .autofocus(true)
                    .textGeometry([line]),
            ])
        }
        rt.update(at: 0.0) { s, _ in s.edit.setCaret(3) }
        _ = rt.renderFrame(at: 0.0)
        let info = rt.focusedCaretInfo(in: rt.flatNodes)
        #expect(info != nil)
        #expect(abs((info?.rect[0] ?? 0) - 30.0) < 1.5)
        #expect(abs((info?.rect[1] ?? 0) - 12.0) < 1.5)
        #expect(abs((info?.rect[3] ?? 0) - 20.0) < 1.5)
    }

    @Test("El.trailingOnLastLine places trailing chip inline when room fits and wraps onto next line when tight")
    func elTrailingOnLastLine() {
        struct S { var width: Float = 300 }
        let rt = Runtime<S>(state: S(), viewport: Vec2(320, 160)) { s, _ in
            col().size(320, 160).itemsStart().instantChanges().children([
                text("Hello world")
                    .key("msg")
                    .w(s.width)
                    .wrap(.wrap)
                    .trailingOnLastLine(8, el().key("ts").size(40, 14)),
            ])
        }
        _ = rt.renderFrame(at: 0.0)
        let msgWide = rt.elements().first(where: { $0.path.hasSuffix("msg") })!
        let tsWide = rt.elements().first(where: { $0.path.hasSuffix("ts") })!
        // Wide container: chip sits on the right side of the same line.
        #expect(tsWide.rect[0] > msgWide.rect[0] + 50)
        #expect(tsWide.rect[1] < msgWide.rect[1] + 20)

        // Very tight container: chip wraps below the text onto an extra line.
        rt.update(at: 0.02) { s, _ in s.width = 65 }
        rt.settleAll()
        _ = rt.renderFrame(at: 0.04)
        let msgTight = rt.elements().first(where: { $0.path.hasSuffix("msg") })!
        let tsTight = rt.elements().first(where: { $0.path.hasSuffix("ts") })!
        #expect(abs(msgTight.rect[2] - 65.0) < 1.0)
        #expect(tsTight.rect[1] > tsWide.rect[1] + 5.0)
        #expect(msgTight.rect[3] > msgWide.rect[3] + 5.0)
    }

    @Test("El.selectionCopyHtml keeps drawn HTML beside selectionCopy by default, overrides on Some, drops on nil")
    func elSelectionCopyHtmlDefaultsAndOverrides() {
        enum HtmlMode { case defaultKeepHtml, customHtml, dropHtml }
        struct S { var mode: HtmlMode = .defaultKeepHtml }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 100)) { s, _ in
            var node: El<S> = text("Hello world")
                .key("t")
                .size(260, 40)
                .selectable(true)
                .selectionCopy { _ in "PLAIN_OVERRIDE" }
            switch s.mode {
            case .defaultKeepHtml:
                break
            case .customHtml:
                node = node.selectionCopyHtml { _ in "<b>CUSTOM_HTML</b>" }
            case .dropHtml:
                node = node.selectionCopyHtml { _ in nil }
            }
            return el().size(300, 100).children([node])
        }
        _ = rt.renderFrame(at: 0.0)
        _ = rt.keyDown(KeyEvent(key: .command("a"), mods: Self.primaryMods), at: 0.01)
        _ = rt.renderFrame(at: 0.02)

        let c0 = rt.copySelectionContent()
        #expect(c0?.text == "PLAIN_OVERRIDE")
        // Net HEAD 7b5713bd4: keeps drawn HTML beside own plain copy when selectionCopyHtml is unset!
        #expect(c0?.html != nil)

        rt.update(at: 0.03) { s, _ in s.mode = .customHtml }
        _ = rt.renderFrame(at: 0.03)
        let c1 = rt.copySelectionContent()
        #expect(c1?.text == "PLAIN_OVERRIDE")
        #expect(c1?.html == "<b>CUSTOM_HTML</b>")

        rt.update(at: 0.04) { s, _ in s.mode = .dropHtml }
        _ = rt.renderFrame(at: 0.04)
        let c2 = rt.copySelectionContent()
        #expect(c2?.text == "PLAIN_OVERRIDE")
        #expect(c2?.html == nil)
    }

    @Test("El.helpAnchor resolves subtree key first, window-wide key second, and falls back when missing")
    func elHelpAnchor() {
        struct S {}
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { _, _ in
            col().size(300, 200).children([
                el().key("owner").size(120, 40).help("Tip").helpAnchor("target").children([
                    el().key("target").size(30, 20),
                ]),
                el().key("remote-owner").size(120, 40).help("Remote").helpAnchor("far"),
                el().key("far").size(50, 25),
                el().key("missing-owner").size(120, 40).help("Fallback").helpAnchor("does-not-exist"),
            ])
        }
        _ = rt.renderFrame(at: 0.0)
        let ownerIdx = rt.nodeByPath[rt.elements().first(where: { $0.path.hasSuffix("owner") })!.path]!
        let targetEl = rt.elements().first(where: { $0.path.hasSuffix("target") })!
        let targetBox = MotionRect(left: targetEl.rect[0], top: targetEl.rect[1], right: targetEl.rect[0] + targetEl.rect[2], bottom: targetEl.rect[1] + targetEl.rect[3])
        #expect(rt.helpAnchorBox(for: ownerIdx) == targetBox)

        let remoteIdx = rt.nodeByPath[rt.elements().first(where: { $0.path.hasSuffix("remote-owner") })!.path]!
        let farEl = rt.elements().first(where: { $0.path.hasSuffix("far") })!
        let farBox = MotionRect(left: farEl.rect[0], top: farEl.rect[1], right: farEl.rect[0] + farEl.rect[2], bottom: farEl.rect[1] + farEl.rect[3])
        #expect(rt.helpAnchorBox(for: remoteIdx) == farBox)

        // Missing key returns nil so tooltip placement falls back to the owner's own box.
        let missingIdx = rt.nodeByPath[rt.elements().first(where: { $0.path.hasSuffix("missing-owner") })!.path]!
        #expect(rt.helpAnchorBox(for: missingIdx) == nil)
    }

    @Test("El.noWrapRange and El.noWrapRanges propagate through style and ElDisplayResolver")
    func elNoWrapRanges() {
        let single: El<Int> = text("alpha beta-gamma delta").noWrapRange(6..<16)
        #expect(single.textStyle.noWrapRanges == [6..<16])

        let multi: El<Int> = text("one two three").noWrapRanges([0..<3, 8..<13])
        #expect(multi.textStyle.noWrapRanges == [0..<3, 8..<13])

        // Case-mapped resolution preserves sanitized ranges.
        let upper: El<Int> = text("ab cd ef").textCase(.uppercase).noWrapRange(3..<5)
        let resolved = ElDisplayResolver.resolveText(el: upper, rawText: "ab cd ef", isSecure: false)
        #expect(resolved.style.noWrapRanges == [3..<5])
    }

    @Test("Tx.offerPrimarySelection and lazy PrimarySelection serve on demand")
    func primarySelectionOfferAndLazyServe() {
        struct S {}
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 100)) { _, _ in
            el().key("btn").size(100, 40).onClick { _, tx in
                tx.offerPrimarySelection("custom-primary")
            }
        }
        _ = rt.renderFrame(at: 0.0)
        rt.pointerDown(at: Vec2(20, 20), at: 0.01)
        rt.pointerUp(at: Vec2(20, 20), at: 0.02)
        _ = rt.renderFrame(at: 0.03)
        // Host claims the offered primary selection with source ID 42, then requests text on demand.
        #expect(rt.clipboardRouting.primary.claim)
        rt.clipboardRouting.primary.source = 42
        #expect(rt.servePrimary() == nil)
        #expect(rt.primaryTextWanted(source: 42))
        #expect(rt.servePrimary() == "custom-primary")

        rt.primarySelectionLost()
        #expect(rt.clipboardRouting.primary.claimed == nil)
        #expect(!rt.primaryTextWanted(source: 42))
    }

    @Test("Menu modal opened over text selection keeps selection alive and copyable; dialog modal clears it")
    func menuModalKeepsSelectionDialogClears() {
        struct S {
            var menuOpen = false
            var dialogOpen = false
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { s, _ in
            el().size(300, 200).children([
                text("Copyable text").key("text").size(240, 40).selectable(true),
                s.menuOpen ? el().key("menu").size(120, 80).role(.menu).modal(true).children([
                    el().key("mi").size(100, 30).role(.menuItem).focusable(true),
                ]) : el(),
                s.dialogOpen ? el().key("dlg").size(160, 100).role(.dialog).modal(true).children([
                    el().key("ok").size(60, 30).focusable(true),
                ]) : el(),
            ])
        }
        _ = rt.renderFrame(at: 0.0)
        _ = rt.keyDown(KeyEvent(key: .command("a"), mods: Self.primaryMods), at: 0.01)
        _ = rt.renderFrame(at: 0.02)
        #expect(rt.copySelectionContent()?.text == "Copyable text")

        // Opening a menu modal keeps selection drawn & copyable.
        rt.update(at: 0.03) { s, _ in s.menuOpen = true }
        _ = rt.renderFrame(at: 0.03)
        #expect(rt.copySelectionContent()?.text == "Copyable text")

        // Opening a non-menu dialog modal clears the behind-dialog selection.
        rt.update(at: 0.04) { s, _ in
            s.menuOpen = false
            s.dialogOpen = true
        }
        _ = rt.renderFrame(at: 0.04)
        #expect(rt.copySelectionContent() == nil)
    }

    @Test("Second primary press cancels held drag at its last position")
    func secondPrimaryPressEndsHeldDrag() {
        struct S {
            var dragEndedCancelled: [Bool] = []
            var dragPoints: [Vec2] = []
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { _, _ in
            el().key("pad").size(300, 200)
                .onDrag { s, drag, _ in s.dragPoints.append(drag.window) }
                .onDragEnd { s, cancelled, _ in s.dragEndedCancelled.append(cancelled) }
        }
        _ = rt.renderFrame(at: 0.0)
        rt.pointerDown(at: Vec2(30, 30), button: .primary, at: 0.01)
        rt.pointerMove(to: Vec2(80, 40), at: 0.02)
        #expect(!rt.state.dragPoints.isEmpty)
        #expect(rt.state.dragEndedCancelled.isEmpty)

        // Second primary press arrives without an intervening pointerUp -> ends prior drag as cancelled!
        rt.pointerDown(at: Vec2(200, 150), button: .primary, at: 0.03)
        #expect(rt.state.dragEndedCancelled == [true])
    }

    @Test("In-window popup fallback receives clicks without being cancelled by releasePointerForPopup")
    func popupFallbackClicksPickItems() {
        struct S {
            var picked: String? = nil
            var fallback: PopupMenuRequest? = nil
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { s, _ in
            el().size(300, 200).children([
                el().key("trigger").size(120, 40).onClick { (_: inout S, tx: inout Tx) in
                    let menu = PopupMenu(entries: [
                        .item(PopupMenuItem(id: "one", title: "One")),
                        .item(PopupMenuItem(id: "two", title: "Two")),
                    ])
                    tx.popupMenu(menu, at: Vec2(20, 50)) { (st: inout S, id: String?, _: inout Tx) in
                        st.picked = id
                        st.fallback = nil
                    }
                },
                s.fallback != nil ? el().key("fallback-menu").size(140, 80).role(.menu).modal(true).children([
                    el().key("opt-one").size(120, 32).role(.menuItem).onClick { _, tx in
                        tx.resolvePopupMenu("one")
                    },
                ]) : el(),
            ])
        }
        rt.forcePopupMenuFallback = true
        rt.onPopupMenu = { st, req, _ in st.fallback = req }
        _ = rt.renderFrame(at: 0.0)
        rt.pointerDown(at: Vec2(20, 20), at: 0.01)
        rt.pointerUp(at: Vec2(20, 20), at: 0.02)
        _ = rt.renderFrame(at: 0.03)
        // Delivering fallback triggers one commit to mount the in-window menu.
        _ = rt.renderFrame(at: 0.035)

        let itemEl = rt.elements().first(where: { $0.role == ElementRole.menuItem })
        #expect(itemEl != nil)
        if let rect = itemEl?.rect {
            let center = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
            // Press spans a frame boundary: `releasePointerForPopup` must NOT cancel clicks on the fallback menu!
            rt.pointerDown(at: center, at: 0.04)
            _ = rt.renderFrame(at: 0.05)
            rt.pointerUp(at: center, at: 0.06)
            _ = rt.renderFrame(at: 0.07)
            #expect(rt.state.picked == "one")
        }
    }

    @Test("liveRect nodes are flagged and skipped during growth-row frame probing")
    func liveRectFlag() {
        let live = Live<MotionRect>(.zero)
        let tracked: El<Int> = El<Int>().size(50, 20).liveRect(Binding(live: live))
        let plain: El<Int> = El<Int>().size(50, 20)
        #expect(tracked.hasLiveRectBinding)
        #expect(!plain.hasLiveRectBinding)
    }

    @Test("touchDragAxis is stored cleanly and KeyPlatform.fromBrowserPlatform maps platforms")
    func touchDragAxisAndBrowserPlatform() {
        let a: El<Int> = El<Int>().touchDragAxis(true)
        let b: El<Int> = El<Int>().touchDragAxis(false)
        #expect(a._cold?.touchDragHorizontal == true)
        #expect(b._cold?.touchDragHorizontal == false)

        #expect(KeyPlatform.fromBrowserPlatform(userAgentDataPlatform: "macOS", navigatorPlatform: "MacIntel") == .mac)
        #expect(KeyPlatform.fromBrowserPlatform(userAgentDataPlatform: "Windows", navigatorPlatform: "Win32") == .windows)
        #expect(KeyPlatform.fromBrowserPlatform(userAgentDataPlatform: "Linux", navigatorPlatform: "Linux x86_64") == .linux)
    }

    @Test("Host system preference sync paths refresh systemCaretBlink on Runtime")
    func hostSystemPreferenceSyncRefreshesCaretBlink() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 80)) { _, _ in el().size(200, 80) }
        let expected = Rune.systemCaretBlink()?.secondsPair

        rt.setSystemCaretBlink((9.5, 9.5))
        #expect(rt.systemCaretBlinkPeriod()?.0 == 9.5)
        _ = rt.syncHostSystemPreferences()
        #expect(rt.systemCaretBlinkPeriod()?.0 == expected?.0)
        #expect(rt.systemCaretBlinkPeriod()?.1 == expected?.1)

        rt.setSystemCaretBlink((8.25, 8.25))
        _ = rt.readSystemAccessibilitySettings()
        #expect(rt.systemCaretBlinkPeriod()?.0 == expected?.0)
        #expect(rt.systemCaretBlinkPeriod()?.1 == expected?.1)

        rt.setSystemCaretBlink((7.75, 7.75))
        rt.readSystemContrastSettings()
        #expect(rt.systemCaretBlinkPeriod()?.0 == expected?.0)
        #expect(rt.systemCaretBlinkPeriod()?.1 == expected?.1)
    }
}
