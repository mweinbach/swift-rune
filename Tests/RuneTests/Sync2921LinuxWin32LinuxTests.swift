import XCTest
@testable import Rune

final class Sync2921LinuxWin32LinuxTests: XCTestCase {

    // MARK: - X11 Activation, Aspect Ratio, Query Cache, Window Menu, WM State & XWayland

    func testX11ActivationAndAspectRatioAndQueryCache() {
        XCTAssertEqual(X11Activation.parseStartupTimestamp("app_123_TIME987654"), 987654)
        XCTAssertNil(X11Activation.parseStartupTimestamp("app_123_TIME"))
        XCTAssertEqual(X11Activation.activeWindowData(token: "x_TIME42"), [1, 42, 0, 0, 0])

        let chunks = X11Activation.removeMessageChunks(token: "id with \"quote\"\\slash")!
        XCTAssertEqual(chunks.first?.kind, .begin)
        XCTAssertEqual(chunks.last?.kind, .continue)
        XCTAssertEqual(chunks.first?.data.count, 20)
        XCTAssertNil(X11Activation.removeMessageChunks(token: ""))

        let r1 = X11AspectRatio.encode((16.0, 9.0))
        XCTAssertEqual(r1?.0, 16)
        XCTAssertEqual(r1?.1, 9)
        let r2 = X11AspectRatio.encode((9.0, 19.5))
        XCTAssertEqual(r2?.0, 6)
        XCTAssertEqual(r2?.1, 13)
        XCTAssertNil(X11AspectRatio.encode((0.0, 10.0)))

        // X11QueryCache reconnects once on disconnect.
        let cache = X11QueryCache<Int>()
        var connects = 0
        let first = cache.query(
            connect: { connects += 1; return connects },
            run: { conn in .answer(conn * 10) }
        )
        XCTAssertEqual(first, 10)
        XCTAssertEqual(connects, 1)
        let reconnected = cache.query(
            connect: { connects += 1; return connects },
            run: { conn in conn == 1 ? .disconnected : .answer(conn * 10) }
        )
        XCTAssertEqual(reconnected, 20)
        XCTAssertEqual(connects, 2)

        XCTAssertEqual(X11WindowMenu.showWindowMenuData(rootX: 100, rootY: 200), [2, 100, 200, 0, 0])
        XCTAssertTrue(X11WindowMenu.advertised(supported: [10, 20], atom: 20))
        XCTAssertFalse(X11WindowMenu.advertised(supported: [0], atom: 0))
    }

    func testX11WmStateAndXWaylandMonitorSelection() {
        let atoms = X11WmState.ActionAtoms(
            gtkShowWindowMenu: 1, minimize: 2, maximizeHorz: 3, maximizeVert: 4,
            fullscreen: 5, close: 6, stateMaximizedHorz: 7, stateMaximizedVert: 8, stateFullscreen: 9
        )
        let snap = X11WmState.RawSnapshot(
            frameExtents: [0, 0, 0, 0],
            clientEdgeConstraints: nil,
            frameEdgeConstraints: nil,
            wmState: [8], // MAXIMIZED_VERT only -> half-tile check
            allowedActions: [2, 3, 4, 5, 6],
            netSupported: [1, 99],
            gtkEdgeConstraintsAtom: 99,
            actionAtoms: atoms,
            requestedDecorations: true,
            hasWmFrame: true,
            isFullscreen: false,
            previousDecorationMode: .server,
            outerRect: .init(x: 0, y: 32, width: 960, height: 1048),
            workArea: .init(x: 0, y: 32, width: 1920, height: 1048)
        )
        let decoded = X11WmState.decodeWmState(snap)
        XCTAssertEqual(decoded.decorationMode, .server) // 1-frame post-fullscreen preservation
        XCTAssertEqual(decoded.tiledEdges, TiledEdges(top: true, right: false, bottom: true, left: true))
        XCTAssertEqual(decoded.actions.windowMenu, true)
        XCTAssertEqual(decoded.actions.maximize, true)
        XCTAssertEqual(decoded.actions.close, true)

        // X11 advertised _GTK_EDGE_CONSTRAINTS absent on window -> TiledEdges.none (NOT nil!).
        XCTAssertEqual(X11WmState.decodeEdgeConstraints(values: nil, advertised: true), TiledEdges.none)
        XCTAssertNil(X11WmState.decodeEdgeConstraints(values: nil, advertised: false))

        // XWayland monitor selection via Wayland logical bounds and Xft scaling.
        let monitors = [
            XWaylandMonitorSelection.RandrMonitor(bounds: [0, 0, 1920, 1080], primary: true, names: ["XWAYLAND0"]),
            XWaylandMonitorSelection.RandrMonitor(bounds: [1920, 0, 3840, 1080], primary: false, names: ["XWAYLAND1"]),
        ]
        let hint = XWaylandMonitorSelection.DisplayHint.fromGeometry(
            native: .wayland("DP-2"),
            name: "DP-2",
            position: (1920, 0),
            size: (3840, 2160),
            scale: 2.0
        )
        XCTAssertEqual(XWaylandMonitorSelection.selectMonitor(monitors: monitors, hint: hint, pointer: nil, xftScale: 1.0), 1)
    }

    // MARK: - Linux Wayland WM State, Titlebar & CPU Handover

    func testLinuxWaylandWmStateTitlebarAndCpuHandover() {
        XCTAssertEqual(LinuxWaylandWmState.decode(nil), .default)
        let v1 = LinuxWaylandWmState.gateConfigure(
            serverDecorations: false,
            tiledEdges: [true, false, true, false],
            capabilitiesBits: LinuxWaylandWmState.capMaximize | LinuxWaylandWmState.capMinimize,
            xdgToplevelVersion: 1
        )
        XCTAssertNil(v1.tiledEdges)
        XCTAssertNil(v1.capabilities)

        var v5 = LinuxWaylandWmState.gateConfigure(
            serverDecorations: false,
            tiledEdges: [true, false, true, true],
            capabilitiesBits: LinuxWaylandWmState.capMaximize | LinuxWaylandWmState.capWindowMenu,
            xdgToplevelVersion: 5
        )
        v5.resizable = false
        let wm = LinuxWaylandWmState.decode(v5)
        XCTAssertEqual(wm.decorationMode, .client)
        XCTAssertEqual(wm.tiledEdges, TiledEdges(top: true, right: false, bottom: true, left: true))
        XCTAssertEqual(wm.actions.maximize, false)
        XCTAssertEqual(wm.actions.windowMenu, true)
        XCTAssertEqual(wm.actions.close, true)

        // GNOME button-layout parsing.
        let rightLayout = LinuxTitlebar.ButtonLayout.parse("appmenu:minimize,maximize,close")
        XCTAssertFalse(rightLayout.leading)
        XCTAssertEqual(rightLayout.buttons, [.minimize, .maximize, .close])
        let leftLayout = LinuxTitlebar.ButtonLayout.parse("close,minimize,maximize:appmenu")
        XCTAssertTrue(leftLayout.leading)
        XCTAssertEqual(leftLayout.buttons, [.maximize, .minimize, .close])
        XCTAssertEqual(LinuxTitlebar.forced("0"), false)
        XCTAssertEqual(LinuxTitlebar.forced("1"), true)
        XCTAssertNil(LinuxTitlebar.forced("auto"))

        // Linux CPU handover PickState prevents switching to unwarmed software GPU.
        var pick = LinuxCpuHandover.PickState.pending(deferSoftware: true)
        XCTAssertEqual(LinuxCpuHandover.stepPick(state: &pick, event: .adapterFound(software: true)).array, [.skipWarmFrame])
        XCTAssertTrue(LinuxCpuHandover.stepPick(state: &pick, event: .needsGpu).isEmpty)
        XCTAssertEqual(LinuxCpuHandover.stepPick(state: &pick, event: .ready).array, [.restartForWarmFrame])
        XCTAssertFalse(LinuxCpuHandover.RetiredFrames(explicitSync: true).canRevive)
        XCTAssertTrue(LinuxCpuHandover.RetiredFrames(explicitSync: false).canRevive)
        XCTAssertEqual(LinuxCpuHandover.dirtyBounds([[10, 20, 50, 60], [30, 5, 100, 40]], size: (80, 50)), [10, 5, 80, 50])
    }

    // MARK: - Linux Services: Color Scheme, Desktop Settings, Languages, Text Scale, Secret Service, Power, DBus, Shortcuts

    func testLinuxColorSchemeSettingsLanguagesAndTextScale() {
        XCTAssertTrue(LinuxColorScheme.gtkThemeIsDark("Adwaita-dark"))
        XCTAssertEqual(LinuxColorScheme.resolveGSettingsDark(colorScheme: "'prefer-dark'", gtkTheme: nil), true)
        XCTAssertEqual(LinuxColorScheme.resolveGSettingsDark(colorScheme: "default", gtkTheme: "Yaru-dark"), true)
        XCTAssertEqual(LinuxColorScheme.resolveGSettingsDark(colorScheme: "default", gtkTheme: "Adwaita"), false)

        let gtkIni = """
        [Settings]
        gtk-theme-name=Adwaita
        gtk-application-prefer-dark-theme=true
        """
        XCTAssertEqual(LinuxColorScheme.parseGtkSettingsIniDark(gtkIni), true)

        let kdeDark = """
        [Colors:Window]
        BackgroundNormal=24,24,28
        [General]
        ColorScheme=BreezeLight
        """
        XCTAssertEqual(LinuxColorScheme.parseKdeGlobalsDark(kdeDark), true)

        // KDE fallback skips gsettings so GNOME default doesn't override KDE dark.
        let kdeResolved = LinuxColorScheme.resolveColorSchemeFallback(
            isKde: true,
            kdeglobals: { nil },
            gsettings: { false },
            gtkIni: { true }
        )
        XCTAssertEqual(kdeResolved, true)

        // DesktopSettingsRegistry deduplicates consecutive equal values and stops after cancel.
        final class SeenBox: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Double] = []
            func append(_ v: Double) { lock.withLock { values.append(v) } }
            func snapshot() -> [Double] { lock.withLock { values } }
        }
        let reg = DesktopSettingsRegistry()
        let seen = SeenBox()
        let watch = reg.watch(namespace: "org.gnome.desktop.interface", key: "text-scaling-factor") { val in
            if let d = val.asDouble {
                seen.append(d)
            }
        }
        reg.offer(namespace: "org.gnome.desktop.interface", key: "text-scaling-factor", value: .double(1.25))
        reg.offer(namespace: "org.gnome.desktop.interface", key: "text-scaling-factor", value: .double(1.25))
        reg.offer(namespace: "org.gnome.desktop.interface", key: "text-scaling-factor", value: .double(1.5))
        watch.cancel()
        reg.offer(namespace: "org.gnome.desktop.interface", key: "text-scaling-factor", value: .double(2.0))
        XCTAssertEqual(seen.snapshot(), [1.25, 1.5])

        // PlatformLanguages & PlatformTextScale.
        XCTAssertEqual(
            PlatformLanguages.posixLanguages { k in
                ["LANGUAGE": "de_AT.UTF-8@euro:en_US:C", "LANG": "fr_FR.UTF-8"][k]
            },
            ["de-AT", "en-US", "fr-FR"]
        )
        let multiSz: [UInt16] = Array("en-US".utf16) + [0] + Array("ja-JP".utf16) + [0, 0] + Array("ignored".utf16) + [0]
        XCTAssertEqual(PlatformLanguages.parseWideMultiSz(multiSz), ["en-US", "ja-JP"])
        XCTAssertTrue(PlatformLanguages.isLocaleSettingChangeArea("Intl"))

        XCTAssertEqual(PlatformTextScale.fromWindowsPercent(150), 1.5)
        XCTAssertEqual(PlatformTextScale.fromIOSCategory("UIContentSizeCategoryLarge"), 1.0)
        XCTAssertEqual(PlatformTextScale.sanitize(100.0), 5.0)
        XCTAssertNil(PlatformTextScale.sanitize(0.0))
        XCTAssertEqual(PlatformTextScale.parseEnv(" 1.25 "), 1.25)
    }

    func testWin32ExactCredentialTargetNames() {
        let target = Win32Credentials.accountTargetName(service: "é:s", account: "Alice")
        XCTAssertEqual(target, "rune:acct:4:é:s:Alice#48bfdad5b05f5012420627d08f58e022")
        XCTAssertNotEqual(target.lowercased(), Win32Credentials.accountTargetName(service: "é:s", account: "alice").lowercased())
        XCTAssertNotEqual(target, Win32Credentials.accountTargetName(service: "é", account: "s:Alice"))
    }

    func testLinuxSecretServicePowerDBusAndWaylandShortcuts() throws {
        struct MockOps: LinuxSecretServiceOps {
            var items: [String: (account: String, secret: [UInt8], modified: UInt64, locked: Bool)] = [:]
            var deleted: [String] = []
            var denyUnlock = false

            mutating func searchItems(service: String) throws(CredentialError) -> (unlocked: [String], locked: [String]) {
                var u: [String] = []
                var l: [String] = []
                for (path, info) in items {
                    if info.locked { l.append(path) } else { u.append(path) }
                }
                return (u, l)
            }
            mutating func unlock(objects: [String]) throws(CredentialError) -> (alreadyUnlocked: [String], prompt: String) {
                denyUnlock ? ([], "/prompt/1") : (objects, "/")
            }
            mutating func promptUnlock(prompt: String) throws(CredentialError) -> [String] { [] }
            mutating func readAlias(_ alias: String) throws(CredentialError) -> String { "/org/freedesktop/secrets/collection/login" }
            mutating func createCollection(label: String, alias: String) throws(CredentialError) -> (created: String, prompt: String) { ("/c", "/") }
            mutating func promptObjectPath(prompt: String) throws(CredentialError) -> String { "/" }
            mutating func createItem(collection: String, service: String, account: String, label: String, secret: [UInt8]) throws(CredentialError) -> (created: String, prompt: String) {
                let path = "\(collection)/new"
                items[path] = (account, secret, 200, false)
                return (path, "/")
            }
            mutating func itemModified(item: String) throws(CredentialError) -> UInt64 { items[item]!.modified }
            mutating func itemAccount(item: String) throws(CredentialError) -> String { items[item]!.account }
            mutating func getSecret(item: String) throws(CredentialError) -> [UInt8] { items[item]!.secret }
            mutating func deleteItem(item: String) throws(CredentialError) -> String {
                deleted.append(item)
                items.removeValue(forKey: item)
                return "/"
            }
            mutating func promptUnit(prompt: String) throws(CredentialError) {}
        }

        var ops = MockOps()
        ops.items["/other/old"] = ("old-user", [1, 2], 100, false)
        try LinuxSecretService.writeWith(ops: &ops, service: "dev.rune.Test", account: "alice", secret: [9, 8, 7])
        XCTAssertEqual(ops.deleted, ["/other/old"])

        let cred = try LinuxSecretService.readWith(ops: &ops, service: "dev.rune.Test")
        XCTAssertEqual(cred?.account, "alice")
        XCTAssertEqual(cred?.secret, [9, 8, 7])

        // Partial/refused unlock throws .denied.
        ops.items["/locked/1"] = ("bob", [3], 300, true)
        ops.denyUnlock = true
        XCTAssertThrowsError(try LinuxSecretService.readWith(ops: &ops, service: "dev.rune.Test")) { err in
            XCTAssertEqual(err as? CredentialError, .denied)
        }

        // Exact reads ignore newer accounts and never prompt for someone else's locked item.
        let service = "dev.rune.Test"
        ops.items["/other/case"] = ("Alice", [4], 400, false)
        ops.items["/other/duplicate"] = ("alice", [5], 201, false)
        let exact = try LinuxSecretService.readAccountWith(ops: &ops, service: service, account: "alice")
        XCTAssertEqual(exact?.secret, [5])
        XCTAssertNil(try LinuxSecretService.readAccountWith(ops: &ops, service: service, account: "missing"))
        XCTAssertThrowsError(try LinuxSecretService.readAccountWith(ops: &ops, service: service, account: "bob"))

        // Write cleanup leaves locked duplicates alone. Explicit deletion removes those too.
        ops.denyUnlock = false
        ops.items["/locked/duplicate"] = ("alice", [6], 99, true)
        ops.deleted.removeAll()
        try LinuxSecretService.writeAccountWith(ops: &ops, service: service, account: "alice", secret: [7])
        XCTAssertEqual(ops.deleted, ["/other/duplicate"])
        let updated = try LinuxSecretService.readAccountWith(ops: &ops, service: service, account: "alice")
        XCTAssertEqual(updated?.secret, [7])
        XCTAssertTrue(try LinuxSecretService.deleteAccountWith(ops: &ops, service: service, account: "alice"))
        XCTAssertFalse(try LinuxSecretService.deleteAccountWith(ops: &ops, service: service, account: "alice"))
        XCTAssertEqual(Set(ops.items.keys), ["/locked/1", "/other/case"])

        // D-Bus compares the UTF-8 attributes byte for byte, including normalization.
        ops.items["/other/accent"] = ("é", [8], 500, false)
        XCTAssertNil(try LinuxSecretService.readAccountWith(ops: &ops, service: service, account: "e\u{301}"))

        // Logind power & lock dedup.
        XCTAssertEqual(LinuxPowerEvents.mapLogindPrepareForSleep(true), .willSleep)
        XCTAssertEqual(LinuxPowerEvents.mapLogindPrepareForSleep(false), .didWake(user: true))
        var lastLocked: Bool? = nil
        XCTAssertEqual(LinuxPowerEvents.stepLogindLockedHint(lastLocked: &lastLocked, locked: true), .screenLocked)
        XCTAssertNil(LinuxPowerEvents.stepLogindLockedHint(lastLocked: &lastLocked, locked: true))
        XCTAssertEqual(LinuxPowerEvents.stepLogindLockedHint(lastLocked: &lastLocked, locked: false), .screenUnlocked)

        // D-Bus Application object path.
        XCTAssertEqual(LinuxDBusApplication.objectPath(for: "dev.rune-app.Notes"), "/dev/rune_app/Notes")
        XCTAssertNil(LinuxDBusApplication.objectPath(for: "single"))
        XCTAssertNil(LinuxDBusApplication.objectPath(for: "dev.1bad.App"))
        XCTAssertEqual(
            LinuxDBusApplication.extractActivationToken(from: ["desktop-startup-id": "tok-1"]),
            "tok-1"
        )

        // Wayland GlobalShortcuts session state machine: bind, failed register restores prior session, shutdown cancels.
        var seq = Seq()
        var sState = WaylandShortcutSession.State<Int, String, String>.initial
        let sc1 = WaylandShortcutSession.PortalShortcut(id: 1, portalId: "open", description: "Open", preferredTrigger: "CTRL+k")
        let sc2 = WaylandShortcutSession.PortalShortcut(id: 2, portalId: "find", description: "Find", preferredTrigger: "CTRL+f")

        let e1 = WaylandShortcutSession.step(seq: &seq, state: &sState, event: .register(items: [sc1], reply: "r1")).array
        guard case .bind(let a1, let list1)? = e1.first else { return XCTFail("Expected bind") }
        XCTAssertEqual(list1, [sc1])

        _ = WaylandShortcutSession.step(
            seq: &seq, state: &sState,
            event: .bindFinished(attempt: a1, result: .success(.init(session: 10, boundPortalIds: ["open"])))
        )

        // Adding sc2 closes session 10 and tries binding [sc1, sc2].
        let e2 = WaylandShortcutSession.step(seq: &seq, state: &sState, event: .register(items: [sc2], reply: "r2")).array
        guard case .closeSession(10)? = e2.first, case .bind(let a2, let list2)? = e2.last else {
            return XCTFail("Expected close + bind")
        }
        XCTAssertEqual(list2, [sc1, sc2])

        // Declining sc2 triggers restore bind for [sc1].
        let e3 = WaylandShortcutSession.step(
            seq: &seq, state: &sState,
            event: .bindFinished(attempt: a2, result: .failure(.permissionDenied))
        ).array
        let hasRestoreBind = e3.contains { eff in
            if case .bind(_, let shortcuts) = eff { return shortcuts == [sc1] }
            return false
        }
        XCTAssertTrue(hasRestoreBind)

        // Shutdown cancels in-flight restore.
        let shut = WaylandShortcutSession.step(seq: &seq, state: &sState, event: .shutdown).array
        XCTAssertTrue(shut.contains { if case .cancelBind = $0 { return true }; return false })
    }
}
