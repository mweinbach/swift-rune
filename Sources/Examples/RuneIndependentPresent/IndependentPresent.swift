// crates/rune/examples/independent_present.rs
import Foundation
import Rune
import RuneMotion

/// Crossing retained cards, isolated opacity, occlusion and a populated scroll range.
/// Pass `--summary` to exercise the two presenters without opening a window.
@main
enum IndependentPresent {
    struct State {
        var swapped = false
        var faded = true
        var threaded = true
        var showPopover = false
        var fallbackBlur = false
        var impulseSeq: UInt64 = 0
        var impulseVelocity = Vec2.zero
        var backHits = 0, frontHits = 0, popoverHits = 0, stageHits = 0, stallsRun = 0

        mutating func fling(_ velocity: Float) {
            impulseSeq += 1
            impulseVelocity = Vec2(0, velocity)
        }
    }

    private static let bg = Color(r: 0.04, g: 0.05, b: 0.07)
    private static let surface = Color(r: 0.09, g: 0.11, b: 0.15)
    private static let border = Color(r: 0.22, g: 0.26, b: 0.34)
    private static let ink = Color(r: 0.92, g: 0.94, b: 0.98)
    private static let muted = Color(r: 0.62, g: 0.67, b: 0.76)
    private static let back = Color(r: 0.17, g: 0.45, b: 0.88)
    private static let front = Color(r: 0.84, g: 0.29, b: 0.36)
    private static let badge = Color(r: 0.96, g: 0.76, b: 0.26)
    private static let popover = Color(r: 0.14, g: 0.17, b: 0.23, a: 0.96)
    private static let buttonBG = Color(r: 0.16, g: 0.20, b: 0.28)
    private static let evenRow = Color(r: 0.11, g: 0.14, b: 0.20)
    private static let oddRow = Color(r: 0.13, g: 0.17, b: 0.24)

    private static func button(_ key: String, _ label: String,
                               _ click: @escaping (inout State) -> Void) -> El<State> {
        el().key(key).p(8).radius(6).bg(buttonBG).border(1, border)
            .onPress(click).child(text(label).color(ink))
    }

    private static func controls(_ s: State) -> El<State> {
        row().gap(8)
            .child(button("btn_swap", "Swap Cards") { $0.swapped.toggle() })
            .child(button("btn_fade", s.faded ? "Opacity: 0.72" : "Opacity: 1.00") { $0.faded.toggle() })
            .child(button("btn_pop", s.showPopover ? "Hide Popover" : "Show Popover") { $0.showPopover.toggle() })
            .child(button("btn_mode", s.threaded ? "Exec: Threaded" : "Exec: Inline") { $0.threaded.toggle() })
            .child(button("btn_blur", s.fallbackBlur ? "Fallback: Blur" : "Eligible 2D") { $0.fallbackBlur.toggle() })
            .child(button("btn_stall", "Stall 50ms") {
                $0.swapped.toggle()
                $0.stallsRun += 1
                #if !os(WASI)
                Thread.sleep(forTimeInterval: 0.050)
                #endif
            })
    }

    private static func cards(_ s: State) -> El<State> {
        let spring = Spring(duration: 0.45, bounce: 0.08)
        let offset: Float = s.swapped ? 360 : 0
        let backSpec = RetainedLayerSpec(id: 1)
            .withTranslationSpring(Vec2(offset, 0), spring: spring)
            .withResourceFence(1).withThreaded(s.threaded)
        let frontSpec = RetainedLayerSpec(id: 2)
            .withTranslationSpring(Vec2(-offset, 0), spring: spring)
            .withOpacitySpring(s.faded ? 0.72 : 1, spring: Spring(duration: 0.3, bounce: 0))
            .withResourceFence(2).withThreaded(s.threaded)
        let backCard: El<State> = el().key("card_back").absolute(x: 30, y: 24).size(190, 96)
            .p(12).radius(10).bg(back).border(1, border).onPress { $0.backHits += 1 }
            .child(col().gap(6)
                .child(text("Back Retained (\(s.backHits))").color(ink))
                .child(text("Click while crossing").color(ink)))
        var frontCard: El<State> = el().key("card_front").absolute(x: 390, y: 24).size(190, 96)
            .p(12).radius(10).bg(front).border(1, ink).onPress { $0.frontHits += 1 }
            .child(col().gap(6)
                .child(text("Front Retained (\(s.frontHits))").color(ink))
                .child(el().key("badge").size(130, 28).p(4).radius(4).bg(badge)
                    .child(text("Isolated Opacity").color(bg))))
        if s.fallbackBlur { frontCard = frontCard.backdropBlur(8) }
        var stage: El<State> = el().key("stage").size(620, 148).radius(10).bg(surface)
            .border(1, border).onPress { $0.stageHits += 1 }
            .child(backCard.retainedLayer(backSpec)).child(frontCard.retainedLayer(frontSpec))
        if s.showPopover {
            stage = stage.child(el().key("popover_overlay").absolute(x: 180, y: 14).size(260, 120)
                .p(14).radius(10).bg(popover).border(1, badge).raise().onPress { $0.popoverHits += 1 }
                .child(col().gap(6)
                    .child(text("Popover Occluder (\(s.popoverHits))").color(ink))
                    .child(text("Painted above retained layers. Blocks hits underneath.").color(muted))))
        }
        return stage
    }

    private static func list(_ s: State) -> El<State> {
        var spec = RetainedLayerSpec(id: 3)
            .withScroll(.vertical(.vertical(0, 960), initialY: 0)).withThreaded(s.threaded)
        if s.impulseSeq > 0 {
            spec = spec.withScrollImpulse(seq: s.impulseSeq, velocity: s.impulseVelocity)
        }
        let rows: [El<State>] = (0..<18).map { index in
            let number = String(format: "%02d", index)
            return el().key("row_\(index)").size(596, 46).p(10).radius(6)
                .bg(index.isMultiple(of: 2) ? evenRow : oddRow)
                .child(text("Retained row #\(number) — clamped inside PopulatedRange [0, 960]").color(ink))
        }
        return el().key("scroll_stage").size(620, 260).p(12).radius(10).bg(surface).border(1, border)
            .child(col().key("retained_list").size(596, 236).gap(6).children(rows).retainedLayer(spec))
    }

    static func view(_ s: State, _ cx: inout Cx<State>) -> El<State> {
        let hits = "Hits — back: \(s.backHits)  front: \(s.frontHits)  popover: \(s.popoverHits)"
            + "  stage: \(s.stageHits)  stalls: \(s.stallsRun)"
        return col().wFull().hFull().p(20).gap(14).bg(bg)
            .child(text("Independent Presentation — Live Retained Layers").color(ink))
            .child(controls(s)).child(text(hits).color(muted)).child(cards(s))
            .child(row().gap(8)
                .child(button("btn_fling_down", "Fling List Down") { $0.fling(1_800) })
                .child(button("btn_fling_up", "Fling List Up") { $0.fling(-1_800) }))
            .child(list(s))
    }

    static let viewport = PresentRect(0, 0, 640, 600)
    static let config = PresenterConfig().withRefreshHz(120)

    static func snapshot() -> SceneSnapshot {
        let bounds = PresentRect(0, 0, 120, 72)
        let back = RetainedLayerDesc(id: 1, generation: 1, localBounds: PresentRect(40, 40, 120, 72), clipRect: viewport)
            .withHitRegion(HitRegion(target: 101, generation: 1, localRect: bounds))
            .withContentId(1001).withResourceFence(1)
        let front = RetainedLayerDesc(id: 2, generation: 1, localBounds: PresentRect(360, 40, 120, 72), clipRect: viewport)
            .withOpacity(0.75).withHitRegion(HitRegion(target: 202, generation: 1, localRect: bounds)).withResourceFence(2)
        let list = RetainedLayerDesc(id: 3, generation: 1, localBounds: PresentRect(40, 150, 560, 400), clipRect: viewport)
            .withScroll(.vertical(.vertical(1000, 2600), initialY: 1400))
            .withHitRegion(HitRegion(target: 303, generation: 1, localRect: PresentRect(0, 1450, 560, 44)))
        return SceneSnapshot(sceneGen: 1, surfaceGen: 1, deviceGen: 1, nextSeq: 1, viewport: viewport,
                             dpiScale: 2, layers: [back, front, list])
    }

    static func motion() -> ScenePatch {
        let spring = Spring(duration: 0.35, bounce: 0)
        return ScenePatch(seq: 1, sceneGen: 2, surfaceGen: 1, deviceGen: 1)
            .withProperty(.setTranslation(id: 1, target: Vec2(320, 0), spring: spring))
            .withProperty(.setTranslation(id: 2, target: Vec2(-320, 0), spring: spring))
            .withProperty(.scrollImpulse(id: 3, velocity: Vec2(0, -12_000)))
    }

    static func inlineFrames() throws -> [PresentedFrame] {
        let presenter = InlinePresenter.withCpuTiming(config: config, viewport: viewport, dpiScale: 2)
        _ = presenter.applySnapshot(snapshot(), nowS: 0)
        try presenter.applyPatch(motion(), nowS: 0)
        return presenter.advanceTo(0.050)
    }

    #if !os(WASI)
    private final class FrameCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func record() { lock.withLock { value += 1 } }
    }

    static func measureStall() throws -> (Int, PresentCadenceStats) {
        let emitted = FrameCounter()
        let presenter = ThreadedPresenter(config: config.withHistoryCapacity(32), viewport: viewport,
            dpiScale: 2, pacing: .displayClock(epoch: ProcessInfo.processInfo.systemUptime)) { _ in
                emitted.record()
            }
        defer { presenter.shutdown() }
        try presenter.submitSnapshot(snapshot(), nowS: presenter.nowS)
        try presenter.submitPatch(motion(), nowS: presenter.nowS)
        _ = presenter.sync()
        let before = emitted.count
        Thread.sleep(forTimeInterval: 0.050)
        return (emitted.count - before, presenter.stats)
    }
    #endif

    static func main() throws {
        if CommandLine.arguments.contains("--summary") {
            let frames = try inlineFrames()
            let y = String(format: "%.1f", frames.last?.layer(3)?.scrollOffset.y ?? 0)
            print("inline fallback: \(frames.count) frames across 50ms window, clamped scroll_y=\(y) (>= 1000.0)")
            #if !os(WASI)
            let (count, stats) = try measureStall()
            print("threaded 120Hz @ 640x600 (2x DPI): \(count) frames emitted during 50ms stall "
                  + "(total=\(stats.submittedFrames), missed=\(stats.missedDeadlines), "
                  + "discarded=\(stats.discardedFrames), scroll_clamps=\(stats.scrollClamps))")
            #endif
            return
        }
        try RuneApp.run(AppSpec(title: "Independent Presentation (Retained Layers)", size: Vec2(680, 590),
                                state: State(), view: view))
    }
}
