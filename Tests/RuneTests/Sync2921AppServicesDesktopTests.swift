import Foundation
import Testing
@testable import Rune

@Suite("Sync2921AppServicesDesktopTests")
struct Sync2921AppServicesDesktopTests {

    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T

        init(_ value: T) { self.value = value }
        func get() -> T { lock.withLock { value } }
        func set(_ next: T) { lock.withLock { value = next } }
    }

    // MARK: - Clipboard (clipboard.rs + clipboard/macos.rs)

    @Test("Clipboard revision bumps on writes, failed writes preserve prior content, and stamps supersede older writes")
    func clipboardRevisionAndImageHelpers() {
        let cb = Clipboard.memory()
        let rev0 = cb.revision()
        cb.writeText("hello")
        let rev1 = cb.revision()
        #expect(rev1 > rev0)
        #expect(cb.readRich().content.text == "hello")

        // Failed write does not bump revision or clobber existing text.
        cb.setFailWrites("injected error")
        cb.writeText("should fail")
        #expect(cb.revision() == rev1)
        #expect(cb.readRich().content.text == "hello")
        cb.setFailWrites(nil)

        // ClipboardImage.fromRGBA validates dimensions & byte count.
        let validImg = ClipboardImage.fromRGBA(width: 2, height: 1, rgba: Data([255, 0, 0, 255, 0, 255, 0, 255]))
        #expect(validImg != nil)
        #expect(ClipboardImage.fromRGBA(width: 0, height: 1, rgba: Data()) == nil)
        #expect(ClipboardImage.fromRGBA(width: 2, height: 2, rgba: Data([0, 0, 0, 0])) == nil)

        if let img = validImg {
            let stamp1 = cb.beginAsyncWrite()
            let stamp2 = cb.beginAsyncWrite()
            // Older stamp1 is superseded by stamp2.
            let res1 = cb.commitImageWrite(img, stamp: stamp1)
            if case .failure(.superseded) = res1 {
                // expected
            } else {
                Issue.record("expected .failure(.superseded), got \(res1)")
            }
            let res2 = cb.commitImageWrite(img, stamp: stamp2)
            if case .success = res2 {
                // expected
            } else {
                Issue.record("expected .success, got \(res2)")
            }
            #expect(cb.revision() > rev1)
            #expect(cb.readRich().image?.width == 2)
            #expect(cb.readRich().image?.height == 1)
        }
    }

    // MARK: - DragOut (drag_out.rs)

    @Test("DragImage hotspot, DragItem MIME validation & caps, and onImage callback")
    func dragImageHotspotAndMimeData() {
        let img = DragImage(
            width: 64,
            height: 32,
            rgba: Data(repeating: 255, count: 64 * 32 * 4)
        ).hotspot(12, 8)
        #expect(img.hotspotPoint == Vec2(12, 8))

        let item = DragItem()
            .text("hello")
            .data("application/x-rune-node", Data([1, 2, 3]))
            .data("Rune Custom Format", Data([9]))
            .data(" trailing-space ", Data([7]))
            .data("bad/mime\0nul", Data([8]))
        #expect(item.data(for: "application/x-rune-node") == Data([1, 2, 3]))
        #expect(item.data(for: "Rune Custom Format") == Data([9]))
        #expect(item.data(for: " trailing-space ") == nil)
        #expect(item.data(for: "bad/mime\0nul") == nil)

        let shownBox = LockedBox<DragImage?>(nil)
        let withCb = item.onImage { shownImg in
            shownBox.set(shownImg)
        }
        withCb.notifyImageShown(img)
        #expect(shownBox.get()?.hotspotPoint == Vec2(12, 8))
    }

    // MARK: - FileDialog / RuneFileHandle (file_dialog.rs)

    private struct CustomFileProvider: FileHandleProvider {
        let storage: Data
        let writes: LockedBox<Data?>

        func readData() throws -> Data {
            storage
        }

        func writeData(_ data: Data) throws {
            writes.set(data)
        }
    }

    @Test("RuneFileHandle supports bytes, path, and custom FileHandleProvider async read/write")
    func fileHandleByteAndProviderAccess() async throws {
        let mem = RuneFileHandle.fromBytes(name: "note.txt", bytes: Data("abc".utf8))
        #expect(mem.name == "note.txt")
        #expect(mem.path == nil)
        let bytes = try await mem.read()
        #expect(bytes == Data("abc".utf8))

        let box = LockedBox<Data?>(nil)
        let provider = CustomFileProvider(storage: Data("from-provider".utf8), writes: box)
        let handle = RuneFileHandle.fromProvider(name: "doc.bin", provider: provider)
        #expect(try await handle.read() == Data("from-provider".utf8))
        try await handle.write(Data("updated".utf8))
        #expect(box.get() == Data("updated".utf8))

        let pathHandle = RuneFileHandle.fromPath("/tmp/rune-nonexistent-handle.txt")
        #expect(pathHandle.path == "/tmp/rune-nonexistent-handle.txt")
        #expect(pathHandle.name == "rune-nonexistent-handle.txt")
    }

    // MARK: - OpenURL & URL Scheme Registry (open_url.rs, open_url/macos.rs, open_url/register.rs)

    @Test("UrlOpener refuses scheme-relative // URLs, encodes non-ASCII outside host, and builds macOS IDNA URLs")
    func openUrlValidationAndIdna() throws {
        let opener = UrlOpener(headless: true)
        #expect(throws: OpenUrlError.invalid) {
            try opener.open("//evil.example/path")
        }
        #expect(throws: OpenUrlError.invalid) {
            try opener.open("   //evil.example")
        }
        let ok = try opener.open("https://example.com/ok")
        #expect(ok == "https://example.com/ok")

        let encoded = UrlOpener.encodeOutsideHost("https://münchen.example/café?q=über")
        #expect(encoded.hasPrefix("https://münchen.example/"))
        #expect(encoded.contains("caf%C3%A9"))
        #expect(encoded.contains("%C3%BCber"))

        let built = UrlOpener.buildMacOSURL("https://example.com/café")
        #expect(built?.host == "example.com")
    }

    @Test("UrlSchemeRegistry validates RFC 3986 schemes and records headless registration")
    func urlSchemeValidationAndHeadlessRegistration() {
        #expect(UrlSchemeRegistry.validateScheme("MyApp+1.0-dev") == .success("myapp+1.0-dev"))
        #expect(UrlSchemeRegistry.validateScheme("") == .failure(.invalid))
        #expect(UrlSchemeRegistry.validateScheme("1bad") == .failure(.invalid))
        #expect(UrlSchemeRegistry.validateScheme("bad space") == .failure(.invalid))

        _ = UrlSchemeRegistry.takeHeadlessRequests()
        let handle = UrlSchemeRegistry.register(scheme: "Rune-Test-Scheme", headless: true)
        if case .success = handle.outcome {
            // expected
        } else {
            Issue.record("expected .success outcome, got \(String(describing: handle.outcome))")
        }
        #expect(UrlSchemeRegistry.takeHeadlessRequests() == ["rune-test-scheme"])
    }

    // MARK: - IncomingFilesInbox & SingleInstance URL schemes (open_url/instance)

    private final class StubURLGlue: IncomingURLGlue, @unchecked Sendable {
        func handledElsewhere() -> Bool { false }
        func install() -> Bool { true }
        func remove() {}
    }

    @Test("IncomingFilesInbox parses RFC 8089 file:// URIs and buffers launch files until listen")
    func incomingFilesInboxAndFileURI() {
        #expect(IncomingFilesInbox.fileURL(fromURI: "file:///tmp/hello%20world.txt")?.path == "/tmp/hello world.txt")
        #expect(IncomingFilesInbox.fileURL(fromURI: "file://localhost/tmp/a.txt")?.path == "/tmp/a.txt")
        #expect(IncomingFilesInbox.fileURL(fromURI: "file://remote-host/tmp/a.txt") == nil)
        #expect(IncomingFilesInbox.fileURL(fromURI: "https://example.com/a.txt") == nil)

        let inbox = IncomingFilesInbox()
        let fileA = URL(fileURLWithPath: "/tmp/a.txt")
        let fileB = URL(fileURLWithPath: "/tmp/b.txt")
        inbox.receive([fileA])
        inbox.launched([fileB]) // launch files ordered ahead of later arrivals

        let received = LockedBox<[[URL]]>([])
        let glue = StubURLGlue()
        let token = inbox.listen(glue: glue) { batch in
            var cur = received.get()
            cur.append(batch)
            received.set(cur)
        }
        #expect(token != nil)
        #expect(received.get() == [[fileB], [fileA]])
        token?.cancel()
    }

    // MARK: - Native Menu & Popup Menu (native_menu/*, popup_menu.rs)

    @Test("StandardMenuItem.resolveYields yields built-in Cmd+Q and standard items when custom item claims chord")
    func menuStandardYieldAndBarWait() {
        let quitItem = StandardMenuItem.YieldItem(
            inAppMenu: true,
            isStandard: false,
            hasTarget: false,
            action: "terminate:",
            equivalent: StandardEquivalent(key: "q", cmd: true, shift: false, alt: false, ctrl: false)
        )
        let customQuit = StandardMenuItem.YieldItem(
            inAppMenu: false,
            isStandard: false,
            hasTarget: true,
            action: "customQuit:",
            equivalent: StandardEquivalent(key: "q", cmd: true, shift: false, alt: false, ctrl: false)
        )
        let copyStd = StandardMenuItem.YieldItem(
            inAppMenu: false,
            isStandard: true,
            hasTarget: false,
            action: "copy:",
            equivalent: StandardEquivalent(key: "c", cmd: true, shift: false, alt: false, ctrl: false)
        )
        let resolved = StandardMenuItem.resolveYields([quitItem, customQuit, copyStd])
        #expect(resolved == ["", "q", "c"])

        // MenuBarWait defers standard menu initialization until end().
        var wait = MenuBarWait()
        #expect(!wait.waits)
        wait.begin()
        #expect(wait.waits)
        #expect(wait.standard(true) == true)
        let owed = wait.end()
        #expect(owed == MenuBarWait.Owed(standard: true))
        #expect(!wait.waits)
        #expect(wait.end() == nil)
    }

    @Test("NativeMenuValidator validates recursive submenus and MenuItem.about; PopupMenuStyle serializes JSON")
    func nativeMenuRecursiveValidationAndPopupStyle() throws {
        struct S {}
        let nested: [NativeMenuItem<S>] = [
            .submenu(
                id: "file.export",
                title: "Export",
                location: .named("File"),
                items: [
                    .withAction(id: "export.pdf", title: "PDF", location: .named("File")) { _, _ in },
                ]
            ),
            .about(title: "About Demo", id: "app.about") { _, _ in },
        ]
        try NativeMenuValidator.validate(nested)
        let found = try NativeMenuValidator.lookupItem(selector: "export.pdf", in: nested)
        #expect(found.id == "export.pdf")
        let aboutItem = try NativeMenuValidator.lookupItem(selector: "app.about", in: nested)
        #expect(aboutItem.id == "app.about")
        #expect(aboutItem.replacesAbout)

        let style = PopupMenuStyle(
            background: Color.srgb(0.1, 0.2, 0.3, 1.0),
            text: Color.srgb(1, 1, 1, 1),
            fontSize: 13,
            cornerRadius: 8
        )
        let json = style.toJSONObject()
        #expect(json["radius"] as? Float == 8)
        #expect(json["fontSize"] as? Float == 13)
        #expect(json["bg"] != nil)
        #expect(json["fg"] != nil)

        var menu = PopupMenu().item("copy", "Copy")
        menu.menuStyle = style
        let show = PopupShow(menu: menu, anchor: .point(40, 50))
        let req = PopupMenuRequest.fromShow(show, anchor: .point(40, 50))
        #expect(req.menu.entries.count == 1)
        #expect(req.menu.menuStyle == style)
    }

    // MARK: - System Tray (tray.rs, tray/macos.rs)

    @Test("TrayIcon.isTemplate, TrayItem.check, MacOSTrayLogic, and DbusMenuModel keep stable IDs")
    func systemTrayParity() throws {
        let icon = TrayIcon(width: 16, height: 16, rgba: Data(repeating: 255, count: 16 * 16 * 4)).template(true)
        #expect(icon.isTemplate)
        #expect(MacOSTrayLogic.classifyClick(isRight: false, control: false) == .activate)
        #expect(MacOSTrayLogic.classifyClick(isRight: true, control: false) == .showMenu)
        #expect(MacOSTrayLogic.classifyClick(isRight: false, control: true) == .showMenu)

        let ptSz = MacOSTrayLogic.iconPointSize(width: 32, height: 16, thickness: 22)
        #expect(ptSz != nil)
        #expect(abs((ptSz?.0 ?? 0) - 36.0) < 0.01)
        #expect(abs((ptSz?.1 ?? 0) - 18.0) < 0.01)

        let phys = MacOSTrayLogic.screenRectToPhysical(x: 100, y: 878, width: 24, height: 22, primaryHeight: 900, scale: 2.0)
        #expect(phys == [200, 0, 48, 44])

        let premult = MacOSTrayLogic.premultiplyRGBA([200, 100, 50, 128, 255, 255, 255, 0])
        #expect(premult[3] == 128)
        #expect(premult[0] == 100)
        #expect(premult[4] == 0 && premult[7] == 0)

        // DbusMenuModel keeps stable IDs across updates and encodes check state.
        var dbus = DbusMenuModel(items: [
            .action(id: "open", label: "Open"),
            .check(id: "mute", label: "Mute", checked: false, enabled: true),
            .separator,
        ])
        let ids1 = dbus.ids
        #expect(ids1.count == 3)
        dbus.update([
            .action(id: "open", label: "Open Window"),
            .check(id: "mute", label: "Mute", checked: true, enabled: true),
            .separator,
        ])
        #expect(dbus.ids == ids1)
        let checkProps = Dictionary(uniqueKeysWithValues: dbus.properties(for: ids1[1]))
        #expect(checkProps["toggle-type"] == .string("checkmark"))
        #expect(checkProps["toggle-state"] == .int(1))
    }

    // MARK: - Quit Request State Machine & MacOSShortcutFallback

    @Test("stepQuitRequest handles asking, defer/cancel, programmatic quit, and handling-phase deferral")
    func quitRequestStateMachine() {
        var state: QuitRequestState = .idle
        // Without hooks -> returnNow immediately.
        #expect(stepQuitRequest(state: &state, event: .osQuitRequested(hasHooks: false, quitting: false)) == [.returnNow])
        #expect(state == .idle)

        // With hooks -> asks asynchronously via terminateLater.
        #expect(stepQuitRequest(state: &state, event: .osQuitRequested(hasHooks: true, quitting: false)) == [.wakeAndReturnLater])
        #expect(state == .asking)
        // Re-entrant OS quit while asking returns later without double wake.
        #expect(stepQuitRequest(state: &state, event: .osQuitRequested(hasHooks: true, quitting: false)) == [.returnLater])

        // Decision while event loop is handling defers reply until loopIdle.
        #expect(stepQuitRequest(state: &state, event: .decided(allow: false)) == [.scheduleReply])
        #expect(stepQuitRequest(state: &state, event: .flushReply(loopState: .handling)).isEmpty)
        #expect(state == .waitingForIdle(allow: false))
        #expect(stepQuitRequest(state: &state, event: .loopIdle) == [.scheduleReply])
        #expect(stepQuitRequest(state: &state, event: .flushReply(loopState: .idle)) == [.sendReply(allow: false)])
        #expect(state == .idle)

        // Programmatic quit while asking upgrades reply to allow:true and suppresses direct exit.
        _ = stepQuitRequest(state: &state, event: .osQuitRequested(hasHooks: true, quitting: false))
        #expect(stepQuitRequest(state: &state, event: .programmaticQuit) == [.scheduleReply, .suppressExit])
        #expect(stepQuitRequest(state: &state, event: .flushReply(loopState: .idle)) == [.sendReply(allow: true)])
    }

    @Test("MacOSShortcutFallback retries as shared only when blocked solely by a disabled symbolic hotkey")
    func shortcutDisabledSymbolicFallback() {
        var seenOptions: [UInt32] = []
        let disabledOnly = [MacOSShortcutFallback.SymbolicEntry(keyCode: 49, modifiers: 256, enabled: false)]
        let res1 = MacOSShortcutFallback.registerWithFallback(
            keyCode: 49,
            modifiers: 256,
            tryRegister: { opt in
                seenOptions.append(opt)
                return opt == MacOSShortcutFallback.exclusiveOption
                    ? (MacOSShortcutFallback.eventHotKeyExistsErr, 0)
                    : (0, 42)
            },
            symbolicHotKeys: { disabledOnly }
        )
        #expect(res1 == .success(42))
        #expect(seenOptions == [MacOSShortcutFallback.exclusiveOption, MacOSShortcutFallback.sharedOption])

        // Enabled symbolic entry -> must NOT retry as shared; returns .alreadyInUse.
        seenOptions.removeAll()
        let enabledEntry = [MacOSShortcutFallback.SymbolicEntry(keyCode: 49, modifiers: 256, enabled: true)]
        let res2 = MacOSShortcutFallback.registerWithFallback(
            keyCode: 49,
            modifiers: 256,
            tryRegister: { opt in
                seenOptions.append(opt)
                return (MacOSShortcutFallback.eventHotKeyExistsErr, 0)
            },
            symbolicHotKeys: { enabledEntry }
        )
        if case .failure(.alreadyInUse) = res2 {
            // expected
        } else {
            Issue.record("expected .failure(.alreadyInUse), got \(res2)")
        }
        #expect(seenOptions == [MacOSShortcutFallback.exclusiveOption])
    }
}
