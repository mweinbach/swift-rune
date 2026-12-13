import Foundation

#if os(WASI)
/// JavaScript selects a slot for the duration of a synchronous export. Its
/// result may be a pointer into the exchange buffer, so switching back must
/// neither resize the buffer nor run user callbacks. The actual atlas and
/// surface generations always stay local to the owning canvas.
@MainActor
final class BrowserCanvasCache {
    var surfaces = WebSurfacePacket.Cache()
    var atlases = WebAtlasHistory()
    var cycle: WebLoopPacket.Base?
}

extension RuneWebReactor {
    static var session: WebBrowserSession? { page?.session(currentCanvas) }

    static var surfaceCache: WebSurfacePacket.Cache {
        get { activeCache.surfaces }
        _modify { yield &activeCache.surfaces }
        set { activeCache.surfaces = newValue }
    }

    static var atlasHistory: WebAtlasHistory {
        get { activeCache.atlases }
        _modify { yield &activeCache.atlases }
        set { activeCache.atlases = newValue }
    }

    static func beginPage(_ session: WebBrowserSession) {
        let page = WebIslandPage(session)
        self.page = page
        currentCanvas = 0
        activeCache = BrowserCanvasCache()
        caches = [0: activeCache]
        page.willUnmount = { id in caches.removeValue(forKey: id) }
    }

    static func releasePage() {
        page?.dispose()
        page = nil
        caches.removeAll()
        currentCanvas = 0
        activeCache = BrowserCanvasCache()
    }
}

@MainActor @_cdecl("rune_web_islands")
func runeWebIslands() -> Int {
    guard RuneWebReactor.currentCanvas == 0, let page = RuneWebReactor.page else { return 0 }
    var failures: [WebIslandPage.Command] = []
    var commands = page.commands { id, reason in
        failures.append(.init(kind: .failure, slot: 0, canvasId: id, message: reason))
    }
    commands.append(contentsOf: failures)
    guard !commands.isEmpty, let data = try? JSONEncoder().encode(commands) else { return 0 }
    return RuneWebReactor.publish(data)
}

@MainActor @_cdecl("rune_web_select_canvas")
func runeWebSelectCanvas(_ slot: Int32) -> Int32 {
    guard slot >= 0, RuneWebReactor.page?.session(slot) != nil else { return -1 }
    let previous = RuneWebReactor.currentCanvas
    if previous != slot {
        let cache = RuneWebReactor.caches[slot] ?? BrowserCanvasCache()
        RuneWebReactor.caches[slot] = cache
        RuneWebReactor.activeCache = cache
        RuneWebReactor.currentCanvas = slot
    }
    return previous
}

@MainActor @_cdecl("rune_web_island_ready")
func runeWebIslandReady(_ slot: Int32, _ ok: Int32) {
    guard slot > 0, let page = RuneWebReactor.page else { return }
    if ok != 0 { page.didMount(slot) }
    else { page.didFail(slot, reason: "the browser could not mount this canvas") }
}

@MainActor @_cdecl("rune_web_island_failed")
func runeWebIslandFailed(_ slot: Int32, _ length: Int) {
    guard slot > 0, let page = RuneWebReactor.page else { return }
    guard length > 0, length <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer else {
        runeWebIslandReady(slot, 0)
        return
    }
    let message = String(decoding: UnsafeRawBufferPointer(start: bytes, count: length), as: UTF8.self)
    page.didFail(slot, reason: message)
}

extension WebApp {
    /// Mount an independent app without replacing the page's active reactor.
    /// A queued mount can be cancelled even before the DOM is consulted.
    @MainActor public static func mountIsland<State>(_ canvasId: String, app: App<State>) throws
        -> (AppHandle<State>, IslandHandle) {
        guard let page = RuneWebReactor.page else { throw WebIslandError("a browser page must already be running") }
        return (app.handle(), try page.mount(canvasId, app: app))
    }
}
#endif
