// crates/rune/src/window/host/init.rs, runtime/{layout_seed,scroll/trackpad}_tests.rs
import Testing
@testable import Rune

@Suite("Desktop window startup and saved geometry", .serialized)
struct DesktopHostInitTests {
    private let size = Vec2(800, 600)
    private typealias Host = App<Int>

    private func app() -> Host { App(title: "notes", size: size, state: 1) { _, _ in el() } }
    private func open(_ app: Host, viewport: Vec2? = nil) -> Runtime<Int> {
        let runtime = app.makeRuntime(viewport: viewport ?? size)
        runtime.configureDesktopWindow(app, key: "notes", resizeEdges: app.resizeEdgesValue, borderless: true)
        runtime.linkPrimarySharedState(owner: app.handle().shared, waker: Waker())
        return runtime
    }

    @Test func trackpadConfigurationReachesEachWindowAndOverlay() throws {
        #expect(open(app()).trackpadMomentum == TrackpadMomentum.nativeDefault)
        #expect(!app().headlessRuntime().trackpadMomentum)
        for enabled in [true, false] {
            let overlay = OverlaySpec(name: "floating", size: Vec2(100, 100), makeState: { 0 }) { _, _ in el() }
            var parent = app().overlay(overlay) { _ in }
                .trackpadMomentum(enabled)
                .overlay(overlay.trackpadMomentum(!enabled)) { _ in }
                .overlay(overlay) { _ in }
            parent.sharedWindow(SharedWindowSpec("peer", title: "peer", size: size) { _, _ in el() })
            let primary = open(parent)
            #expect(primary.windowKey == "notes")
            #expect(primary.resizeEdgesConfig().1)
            #expect(primary.trackpadMomentum == enabled)
            let child = try #require(parent.childWindows.first?.nativeHostEntry)
            let peer = try #require(child.createRuntime(
                pixelScale: 1, systemDark: false, reducedMotion: false, waker: Waker()
            ) as? Runtime<Int>)
            #expect(peer.trackpadMomentum == enabled)
            let overlays = parent.createAttachedOverlays().compactMap { $0 as? OverlayHandle<Int> }
            defer { overlays.forEach { $0.close() } }
            #expect(overlays.map { $0.runtime.trackpadMomentum } == [enabled, !enabled, enabled])
            #expect(app().trackpadMomentum(enabled).headlessRuntime().trackpadMomentum == enabled)
        }
    }

    private final class History {
        var reads: [Float?] = []
        var saved: [LayoutSeed] = []
        var events: [String] = []
    }

    private func launch(
        _ history: History, side: Float = 200, zoom: Float = 1,
        seed: LayoutSeed? = nil, viewport: Vec2? = nil
    ) -> Runtime<Int> {
        let builder = App(title: "notes", size: size, state: 1) { _, cx in
            cx.zoom(zoom)
            let width = cx.layout("side")?[2]
            history.reads.append(width)
            return row().sizeFull()
                .child(el().key("side").w(side).hFull())
                .child(el().key("label").w(width ?? 10).h(20))
        }
        .layoutSeed(seed) { history.saved.append($0); history.events.append("save") }
        .onRest { _, _ in history.events.append("rest"); return false }
        .onClose { _, _ in history.events.append("close"); return true }
        .onQuit { _, _ in history.events.append("quit") }
        let runtime = open(builder, viewport: viewport)
        runtime.frame(at: 0)
        return runtime
    }

    @Test func firstSettledLayoutIsSavedOnceBeforeEachLifecycleHook() throws {
        for reason in ["rest", "close", "quit"] {
            let history = History()
            let rt = launch(history)
            #expect(history.reads.count >= 2)
            let seed = try #require(rt.firstLayoutSeed)
            #expect(history.events.isEmpty)
            rt.setViewport(Vec2(700, 600), pixelScale: 1)
            rt.frame(at: 0.1)
            switch reason {
            case "rest": rt.rest()
            case "close": #expect(rt.dispatchClose())
            default: rt.dispatchQuit()
            }
            #expect(history.saved == [seed])
            #expect(history.events == ["save", reason])
            rt.rest()
            rt.dispatchQuit()
            #expect(history.saved == [seed])
        }
    }

    @Test func unchangedSeedAvoidsSecondViewRunAndRedundantSaves() throws {
        for zoom: Float in [1, 1.25] {
            let seed = try #require(launch(History(), zoom: zoom).firstLayoutSeed)
            let history = History()
            let rt = launch(history, zoom: zoom, seed: seed)
            #expect(history.reads == [200])
            #expect(rt.firstLayoutSeed == seed)
            rt.rest()
            #expect(history.events == ["rest"])
            #expect(history.saved.isEmpty)
        }
    }

    @Test func staleAndForeignSeedsCannotOverrideFreshLayout() throws {
        var seed = try #require(launch(History()).firstLayoutSeed)
        let changed = History()
        let rt = launch(changed, side: 120, seed: seed)
        #expect(changed.reads.first == .some(200))
        #expect(changed.reads.last == .some(120))
        #expect(rt.firstLayoutSeed == launch(History(), side: 120).firstLayoutSeed)
        rt.dispatchQuit()
        #expect(changed.saved.count == 1 && changed.saved.first == rt.firstLayoutSeed)

        let wrongSize = History()
        let other = launch(wrongSize, seed: seed, viewport: Vec2(700, 600))
        #expect(wrongSize.reads.first == .some(nil))
        #expect(other.firstLayoutSeed?.viewport == [700, 600])

        var malformed = seed
        malformed.rects["side"] = [0, 1]
        let truncated = History()
        let recovered = launch(truncated, seed: malformed)
        #expect(truncated.reads.first == .some(nil))
        #expect(recovered.firstLayoutSeed == seed)

        seed.rects["unused"] = [10, 10, 10, 10]
        let pruned = History()
        let fresh = launch(pruned, seed: seed)
        #expect(pruned.reads == [200])
        #expect(fresh.firstLayoutSeed?.rects.keys.contains("unused") == false)
    }
}

extension DesktopHostInitTests {
    @Test func fitUsesTheBoundWindowAndClampsToContentLimits() {
        var calls: [String?] = []
        let builder = App(title: "fit", size: size, state: 10) { state, cx in
            calls.append(cx.windowKey)
            return el().wFull().h(Float(state))
        }
        .turnScope(enter: { $0 += 52 }, leave: { $0 -= 52 })
        .fitContentHeight()
        let runtime = open(builder)
        let natural = runtime.initialContentSize(limits: ((20, 20), nil))
        #expect(natural == Vec2(800, 62))
        #expect(runtime.state == 10)
        let clamped = runtime.initialContentSize(limits: ((10, 70), (500, 100)))
        #expect(clamped == Vec2(500, 70))
        #expect(runtime.windowViewport() == clamped)
        #expect(calls == ["notes", "notes"])

        let ordinary = open(app())
        #expect(ordinary.initialContentSize(limits: ((1, 1), nil)) == size)
    }

    @Test func hostedWindowKeyIsSeparateFromTheDisplayTitle() {
        let named = WindowHandle(title: "Journal", windowKey: "main")
        #expect(named.key == "main")
        named.setTitle("Draft")
        #expect(named.key == "main")
        #expect(WindowHandle(title: "Legacy").key == "Legacy")
    }
}
