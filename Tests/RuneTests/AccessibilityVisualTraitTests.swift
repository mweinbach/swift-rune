import Testing
@testable import Rune

@Suite("Host accessibility visual preferences")
struct AccessibilityVisualTraitTests {
    private final class Views {
        var draws = 0
        var memos = 0
        var values: [Bool] = []
    }

    @Test func adapterReactsBeforeVoiceOverIsActiveAndCoalescesNotifications() {
        let rt = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 2) { _, _ in el().sizeFull() }
        _ = rt.frame(at: 0)
        let adapter = IOSAccessibilityAdapter()
        for enabled in [true, false] {
            let traits: AccessibilityVisualTraits = enabled
                ? [.boldText, .buttonShapes, .differentiateWithoutColor, .invertColors, .largeContentViewerEnabled] : []
            AccessibilityVisualTraits.$override.withValue(traits) {
                adapter.requestSettingsRefresh()
                adapter.requestSettingsRefresh()
                #expect(adapter.receive(rt))
                #expect(!adapter.receive(rt))
                #expect(rt.boldText() == enabled)
                #expect(rt.buttonShapes() == enabled)
                #expect(rt.differentiateWithoutColor() == enabled)
                #expect(rt.invertColors() == enabled)
                #expect(rt.largeContentViewerEnabled() == enabled)
                _ = rt.frame(at: 0)
            }
        }
    }

    @Test func settingsAreWindowLocalAndRebuildEveryMemoOnlyWhenChanged() {
        let seen = Views()
        let runtime = Runtime(state: (), viewport: Vec2(240, 150), pixelScale: 1) { _, cx in
            seen.draws += 1
            seen.values = [cx.boldText(), cx.buttonShapes(), cx.differentiateWithoutColor(),
                           cx.invertColors(), cx.largeContentViewerEnabled()]
            return memo("visual", 1) {
                seen.memos += 1
                return el().size(30, 30)
            }
        }
        let setters: [(Bool) -> Void] = [runtime.setBoldText, runtime.setButtonShapes,
            runtime.setDifferentiateWithoutColor, runtime.setInvertColors, runtime.setLargeContentViewerEnabled]
        func check(_ tick: Int, _ expected: [Bool]) {
            _ = runtime.frame(at: Double(tick) * 0.1)
            #expect([runtime.boldText(), runtime.buttonShapes(), runtime.differentiateWithoutColor(),
                     runtime.invertColors(), runtime.largeContentViewerEnabled()] == expected)
            #expect(seen.values == expected)
        }
        var values = Array(repeating: false, count: setters.count)
        check(0, values)
        for setter in setters { setter(false) }
        check(1, values)
        #expect(seen.draws == 1 && seen.memos == 1)
        for (i, setter) in setters.enumerated() {
            setter(true)
            values[i] = true
            check(2 + i * 2, values)
            setter(true)
            check(3 + i * 2, values)
            #expect(seen.draws == i + 2 && seen.memos == i + 2)
        }
        for setter in setters { setter(false) }
        check(12, Array(repeating: false, count: setters.count))
        #expect(seen.draws == 7 && seen.memos == 7)
    }
}
