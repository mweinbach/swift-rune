import Rune
import RuneNotify

@main
enum RuneElectronPortApp {
    static func makeApp(prefs: Prefs = .memory(), tray: ElectronTray? = nil) -> App<Workspace> {
        let initial = Workspace(prefs: prefs)
        var app = App(title: "Electron Port", size: Vec2(760, 500), state: initial, view: electronView)
            .appId(electronAppID)
            .minSize(560, 380)
            .onKey(onKey)
            .scene("default") { _, _ in }
            .scene("unsaved-close") { state, _ in
                state.docs[0].dirty = true
                state.prompt = .close(.main)
                state.status = "Unsaved changes in Migration checklist"
            }
            .scene("unsaved-quit") { state, _ in
                state.docs[0].dirty = true
                state.docs[1].dirty = true
                state.prompt = .quit
                state.status = "2 unsaved documents before quit"
            }
            .scene("deep-link") { state, _ in state.openDeepLinkState("architecture") }
            .keepRunning()
            .onPlacement(onPlacement)
            .onCloseRequest(onCloseRequest)
            .onQuitRequest(onQuitRequest)
            .onQuit { state, _ in state.flushPlacementsOnQuit() }
            .onOpenUrl { state, url, tx in state.openDeepLink(url, &tx) }
        if let placement = initial.placements[.main] { app = app.windowPlacement(placement) }
        for item in nativeMenuItems() { app = app.menuItem(item) }
        var spec = SharedWindowSpec(WindowSlot.secondary.rawValue, title: "Secondary Document — Electron Port",
                                    size: Vec2(660, 460), view: electronView)
            .minSize(Vec2(480, 360))
            .keepRunning()
            .onKey(onKey)
            .onCloseRequest(onCloseRequest)
            .onPlacement(onPlacement)
        if let placement = initial.placements[.secondary] { spec = spec.windowPlacement(placement) }
        let secondary = app.sharedWindow(spec)
        let handle = app.handle()
        if tray != nil { installNotificationClickHandler(handle) }
        return app.initState {
            var state = initial
            state.appHandle = handle
            state.secondaryWindow = secondary
            return state
        }.onWindow { window in
            handle.update { state, tx in
                state.mainWindow = window
                state.syncWindowChrome(.main, &tx)
            }
        }.onReady { _ in
            guard let tray else { return }
            MainActor.assumeIsolated { tray.install(handle, secondary: secondary) }
        }
    }

    static func makeSpec() -> AppSpec<Workspace> { makeApp().intoSpec() }

    @MainActor
    static func main() {
        let headless = ToolingArgs.parse().isHeadlessRequested || CommandLine.arguments.contains("--headless")
        RuneAppIdentity.setAppId(electronAppID)
        SingleInstance.setUrlSchemes([electronScheme])
        if !headless {
            guard SingleInstance.claim(id: electronAppID) else { return }
            let identity = NotificationIdentity(id: electronAppID, name: "Electron Port", activationScheme: electronScheme)
            if case .failure(let error) = RuneNotify.registerWithResult(identity) {
                RuneStandardIO.error("electron-port: notification register skipped: \(error)\n")
            }
        }
        let tray = headless ? nil : ElectronTray()
        defer {
            tray?.remove()
            if !headless { SingleInstance.release() }
        }
        makeApp(prefs: headless ? .memory() : .open(appId: electronAppID), tray: tray).runOrExit()
    }
}
