import Testing
@testable import Rune

@MainActor
@Suite("Window backdrop negotiation")
struct WindowBackdropSupportTests {
    @Test func wireBitsSeparateEffectiveBackdropFromAvailability() {
        let all: [WindowBackdrop] = [.none, .mica, .micaAlt, .acrylic, .blur]
        #expect(WindowBackdrop.default == .none)
        #expect(all.map(\.hostTag) == [0, 1, 2, 3, 4])
        #expect(all.map(\.supportBit) == [0, 1, 2, 4, 8])
        #expect(all.map(\.isActive) == [false, true, true, true, true])
        for mask: UInt8 in 0...15 {
            let supported = all.filter { mask & $0.supportBit != 0 }
            var facts = WindowBackdropSupport(supported)
            #expect(facts.bits == mask)
            #expect(all.filter(facts.contains) == [.none] + supported)
            facts.set(.none, supported: false)
            #expect(facts.bits == mask)
            #expect(facts.contains(.none))
        }
    }

    @Test func portableOptionsCannotDiscardAnAppBackdrop() {
        let app = App("backdrop", size: Vec2(320, 240), init: { 0 }) { _, _ in el() }
            .windowBackdrop(.mica)
        let fromApp = AppWindowSpec(app: app)
        #expect(fromApp.windowBackdrop == .mica)
        let amended = fromApp.windowBackdrop(.micaAlt).options(WindowOptions(transparent: true))
        #expect(amended.windowBackdrop == .micaAlt)
        #expect(amended.windowBackdrop.resolvingFallback(amended.options.windowBackdrop) == .micaAlt)
        #expect(WindowBackdrop.none.resolvingFallback(.blur) == .blur)
        let panel = OverlaySpec(name: "panel", size: Vec2(120, 60), makeState: { 0 }) { _, _ in el() }
        #expect(panel.options.windowBackdrop == .none)
        #expect(panel.windowBackdrop(.acrylic).options.windowBackdrop == .acrylic)
    }

    @Test func handlesPreserveOrderWhileTransactionsLatchUntilTheHostResponds() {
        let handle = WindowHandle(key: "backdrop")
        handle.setWindowBackdrop(.mica)
        handle.setWindowBackdrop(.acrylic)
        handle.setWindowBackdrop(.none)
        #expect(handle.takeExtendedHeadless() == [
            .setWindowBackdrop(.mica), .setWindowBackdrop(.acrylic), .setWindowBackdrop(.none),
        ])
        #expect(handle.takeExtendedHeadless().isEmpty)
        handle.setTransparent(true)
        handle.setTransparent(false)
        #expect(handle.takeHeadless().map(\.request) == [.setTransparent(true), .setTransparent(false)])
        let rt = Runtime(state: 0, viewport: Vec2(320, 240)) { _, _ in el() }
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            tx.setWindowBackdrop(.blur)
            tx.setWindowBackdrop(.micaAlt)
            tx.setWindowTransparent(false)
            tx.setWindowTransparent(true)
        }
        #expect(rt.windowBackdrop() == .none)
        #expect(!rt.transparent())
        #expect(rt.takeWindowBackdrop() == .micaAlt)
        #expect(rt.takeWindowBackdrop() == nil)
        #expect(rt.takeWindowTransparentRequest() == true)
        #expect(rt.takeWindowTransparentRequest() == nil)
        #expect(rt.windowBackdrop() == .none && !rt.transparent())
    }

    @Test func implicitNoneIsStableAcrossMemoAndClearedChildChrome() {
        let cache = MemoCache()
        var facts: [[WindowBackdrop]] = []
        let rt = Runtime(state: 0, viewport: Vec2(320, 240)) { _, cx in
            let all: [WindowBackdrop] = [.none, .mica, .blur]
            let supported = all.filter(cx.windowBackdropSupported)
            var nested: Cx<Int> = cx.retype()
            nested.clearChrome()
            let local = all.filter(nested.windowBackdropSupported)
            return memo("backdrop", deps: 1, cache: cache) {
                facts += [supported, local]
                return el()
            }
        }
        _ = rt.frame(at: 0)
        #expect(facts == [[.none], [.none]])
        rt.setSupportedWindowBackdrops([.none])
        rt.setWindowBackdropSupported(.none, false)
        _ = rt.frame(at: 0.1)
        #expect(facts.count == 2)
        rt.setSupportedWindowBackdrops([.blur, .none])
        _ = rt.frame(at: 0.2)
        #expect(facts.suffix(2) == [[.none, .blur], [.none]])
        rt.setSupportedWindowBackdrops([.blur])
        _ = rt.frame(at: 0.3)
        #expect(facts.count == 4)
        rt.setWindowBackdropSupported(.mica, true)
        rt.setWindowBackdropSupported(.blur, false)
        _ = rt.frame(at: 0.4)
        #expect(facts.suffix(2) == [[.none, .mica], [.none]])
        #expect(facts.count == 6)
    }
}
