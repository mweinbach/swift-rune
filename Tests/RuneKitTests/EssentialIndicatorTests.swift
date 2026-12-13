import Testing
import RuneMotion
@testable import Rune
@testable import RuneKit

@MainActor
struct EssentialIndicatorTests {
    enum Part: CaseIterable {
        case spinner, compact, loader, progress, tab, row
    }

    private func make(_ part: Part, reduced: Bool, essential: Bool) -> Runtime<Void> {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: (), viewport: Vec2(240, 80), pixelScale: 2, systemDark: true) { _, _ in
            let control: El<Void>
            switch part {
            case .spinner, .compact:
                control = Spinner<Void>().compact(part == .compact).essential(essential).build(kit)
            case .loader:
                control = Loader<Void>().essential(essential).build(kit)
            case .progress:
                control = Progress<Void>(value: nil).essential(essential).build(kit)
            case .tab:
                control = TabStrip<Void>(key: "tabs")
                    .tabs([StripTabItem<Void>(id: "a", title: "One").status(.busy)])
                    .busyEssential(essential).onClose { _, _, _ in }.build((), kit: kit)
            case .row:
                control = SidebarRow<Void>("Build").status(.busy).busyEssential(essential).build(kit)
            }
            return col().key("root").size(240, 80).p(8).child(control)
        }
        rt.setSystemReducedMotion(reduced)
        return rt
    }

    private func pose(_ part: Part, _ rt: Runtime<Void>, _ frame: RenderFrame) -> [Float] {
        switch part {
        case .progress:
            return rt.element(byKey: "progress-fill").map { [$0.rect[0]] } ?? []
        case .loader:
            return frame.instances.compactMap {
                $0.params.y == KIND_GLYPH ? $0.params.x : ($0.params.y == KIND_LAYER ? $0.border.y : nil)
            }
        case .spinner, .compact, .tab, .row:
            return frame.instances.compactMap {
                $0.params.y == KIND_RECT && $0.fill.w > 0 && $0.rect.z <= 8 && $0.rect.z == $0.rect.w
                    ? $0.params.w : nil
            }
        }
    }

    @Test(arguments: Part.allCases)
    func optInKeepsMotionAndCadenceUnderReduceMotion(_ part: Part) throws {
        let held = make(part, reduced: true, essential: false)
        let rest = pose(part, held, held.renderFrame(at: 0))
        #expect(!rest.isEmpty)
        #expect(!held.isAnimating && held.motionWakeDeadline() == nil)
        #expect(pose(part, held, held.renderFrame(at: 0.5)) == rest)

        let kept = make(part, reduced: true, essential: true)
        let full = make(part, reduced: false, essential: false)
        let first = pose(part, kept, kept.renderFrame(at: 0))
        #expect(pose(part, full, full.renderFrame(at: 0)) == first)
        var last = first
        var moved = false
        for n in 1...12 {
            #expect(kept.motionWakeDeadline() == full.motionWakeDeadline())
            let t = Double(n) / 30
            last = pose(part, kept, kept.renderFrame(at: t))
            #expect(pose(part, full, full.renderFrame(at: t)) == last)
            moved = moved || first != last
        }
        #expect(moved && kept.reducedMotion && !full.reducedMotion)
    }

    @Test(arguments: [Part.spinner, .compact, .loader, .tab, .row])
    func pacedEssentialIndicatorsTakeTheSameStepsAsFullPaint(_ part: Part) throws {
        let kept = make(part, reduced: true, essential: true)
        kept.frame(at: 0)
        for _ in 0..<12 {
            let deadline = try #require(kept.motionWakeDeadline())
            let delta = deadline - kept.currentTime
            #expect(delta > 0)
            let result = try kept.loopStepCheckedHeadless(dt: delta).get()
            #expect(result.count == 0 && result.worst == 0)
        }
        let held = make(part, reduced: true, essential: false)
        held.frame(at: 0)
        switch held.loopStepCheckedHeadless(dt: 1.0 / 30) {
        case .failure(let reason): #expect(reason.reason == "no loop")
        case .success: Issue.record("A held indicator has no running loop")
        }
    }

    @Test func customBusyTabsAreIndependentOfTheOptIn() {
        for customFirst in [true, false] {
            let kit = Kit.neutral(dark: true)
            let rt = Runtime(state: (), viewport: Vec2(240, 80)) { _, _ in
                let tabs = TabStrip<Void>(key: "tabs")
                    .tabs([StripTabItem<Void>(id: "a", title: "One").status(.busy)])
                    .onClose { _, _, _ in }
                let custom: (Kit) -> El<Void> = { _ in el().key("custom").size(7, 3).bg(.white) }
                return (customFirst
                    ? tabs.busyIndicator(custom).busyEssential()
                    : tabs.busyEssential().busyIndicator(custom)).build((), kit: kit)
            }
            rt.setSystemReducedMotion(true)
            rt.frame(at: 0)
            #expect(rt.element(byKey: "custom")?.rect[2] == 7)
            #expect(rt.motionWakeDeadline() == nil && !rt.isAnimating)
        }
    }
}
