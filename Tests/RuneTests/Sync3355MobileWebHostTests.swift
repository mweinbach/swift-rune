import Foundation
import Testing
@testable import Rune

/// Web host side of the 1f3a96306..dc55e616e upstream sync (slice S4 web host).
@Suite("Sync 3355 Mobile/Web host")
@MainActor
struct Sync3355MobileWebHostTests {

    // MARK: - App.devState (2f975a394)

    @Test("dev-state storage keys are deterministic, prefixed, 32 hex digits and scoped by path, title and canvas")
    func devStateStorageKey() {
        let key = WebDevState.storageKey(title: "Notes", canvasId: nil, pathname: "/app")
        #expect(key.hasPrefix("rune.dev_state.v1:"))
        let hex = key.dropFirst("rune.dev_state.v1:".count)
        #expect(hex.count == 32)
        #expect(hex.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(key == WebDevState.storageKey(title: "Notes", canvasId: nil, pathname: "/app"))
        #expect(key != WebDevState.storageKey(title: "Notes", canvasId: nil, pathname: "/other"))
        #expect(key != WebDevState.storageKey(title: "Notes 2", canvasId: nil, pathname: "/app"))
        #expect(key != WebDevState.storageKey(title: "Notes", canvasId: "main", pathname: "/app"))
        // Length prefixes keep field boundaries distinct.
        #expect(WebDevState.storageKey(title: "ab", canvasId: nil, pathname: "c")
            != WebDevState.storageKey(title: "b", canvasId: nil, pathname: "ca"))
        // An empty canvas id is still a mounted canvas, unlike none.
        #expect(WebDevState.storageKey(title: "", canvasId: "", pathname: "")
            != WebDevState.storageKey(title: "", canvasId: nil, pathname: ""))
    }

    @Test("dev-state payloads are RFC 4648 base64 within the 3 MiB raw / 4 MiB encoded caps")
    func devStatePayloadCodec() throws {
        #expect(WebDevState.maxRawBytes == 3 * 1024 * 1024)
        #expect(WebDevState.maxEncodedBytes == 4 * 1024 * 1024)
        #expect(WebDevState.encodePayload([]) == "")
        #expect(WebDevState.encodePayload(Array("f".utf8)) == "Zg==")
        #expect(WebDevState.encodePayload(Array("fo".utf8)) == "Zm8=")
        #expect(WebDevState.encodePayload(Array("foobar".utf8)) == "Zm9vYmFy")
        let bytes = (0..<1000).map { UInt8($0 & 0xff) }
        let encoded = try #require(WebDevState.encodePayload(bytes))
        #expect(encoded == Data(bytes).base64EncodedString())
        #expect(WebDevState.decodePayload(encoded) == bytes)
        #expect(WebDevState.decodePayload("") == [])
        #expect(WebDevState.encodePayload([UInt8](repeating: 0, count: WebDevState.maxRawBytes + 1)) == nil)
        #expect(WebDevState.encodePayload([UInt8](repeating: 0, count: WebDevState.maxRawBytes))?.utf8.count == WebDevState.maxEncodedBytes)
    }

    @Test("dev-state decoding rejects bad length, characters, padding and non-canonical trailing bits")
    func devStatePayloadRejects() {
        #expect(WebDevState.decodePayload("Zg=") == nil)
        #expect(WebDevState.decodePayload("Zg=a") == nil)
        #expect(WebDevState.decodePayload("Zg==Zg==") == nil)
        #expect(WebDevState.decodePayload("Zh==") == nil)
        #expect(WebDevState.decodePayload("Zm9=") == nil)
        #expect(WebDevState.decodePayload("Zm-v") == nil)
        #expect(WebDevState.decodePayload(String(repeating: "A", count: WebDevState.maxEncodedBytes + 4)) == nil)
    }

    @Test("the web host saves and restores dev state through its hooks and ignores corrupt payloads")
    func devStateHostRoundTrip() throws {
        let host = WebAppHost(spec: AppSpec(title: "Draft", size: Vec2(200, 100), state: "") { _, _ in el() })
        #expect(host.devStateKey(pathname: "/") == nil)
        #expect(host.saveDevState() == nil)
        host.devState = WebDevStateHooks(save: { Array($0.utf8) }, restore: { state, bytes in state = String(decoding: bytes, as: UTF8.self) })
        #expect(host.devStateKey(pathname: "/") == WebDevState.storageKey(title: "Draft", canvasId: nil, pathname: "/"))
        host.runtime.state = "hello"
        let saved = try #require(host.saveDevState())
        host.runtime.state = ""
        #expect(host.restoreDevState(encoded: "%%%%") == false)
        #expect(host.runtime.state == "")
        #expect(host.restoreDevState(encoded: saved))
        #expect(host.runtime.state == "hello")
        #expect(host.runtime.hasPendingCommit)
    }

    // MARK: - App.onFrameEncoded (758bb9eb9)

    @Test("each frame the page draws is reported to onFrameEncoded, numbered")
    func frameEncodedReports() throws {
        final class Box: @unchecked Sendable { var reports: [FrameEncoded] = [] }
        let box = Box()
        let app = App(title: "Frames", size: Vec2(120, 80), dark: false, state: 0) { _, _ in el().w(40).h(20) }
            .onFrameEncoded { box.reports.append($0) }
        let host = WebAppHost(app: app)
        _ = try host.renderFrame(at: 0)
        _ = try host.renderFrame(at: 0.016)
        #expect(box.reports.count == 2)
        #expect(box.reports.map(\.seq) == [0, 1])
        #expect(box.reports.allSatisfy { $0.outcome == .drawn && $0.updateMs >= 0 && $0.frameMs >= $0.updateMs })
        let quiet = WebAppHost(spec: AppSpec(title: "Quiet", size: Vec2(50, 50), state: 0) { _, _ in el() })
        _ = try quiet.renderFrame(at: 0)
        #expect(quiet.frameReports.wanted == false)
    }

    // MARK: - Key modifier state (39ebfbf6f, bcd0aec10)

    @Test("browser lock keys, AltGraph and Hyper round-trip the syncMods bits and map to chord mods")
    func keyModifierState() {
        let all = WebKeyModifierState(bits: 0x1ff)
        #expect(all.capsLock && all.numLock && all.scrollLock && all.altGraph && all.hyper)
        #expect(all.bits == 0x1ff)
        #expect(WebKeyModifierState(bits: 16 | 256).anyLock)
        let hyper = WebKeyModifierState(hyper: true)
        #expect(hyper.mods.logo == false, "Hyper never sets logo")
        let meta = WebKeyModifierState(meta: true)
        #expect(meta.mods.logo && meta.mods.cmd)
        let altGr = WebKeyModifierState(ctrl: true, alt: true, altGraph: true)
        #expect(altGr.mods.ctrl == false && altGr.mods.alt == false)
    }

    @Test("the web host tracks modifier snapshots from key events and clears them on blur")
    func keyModifierStateHost() throws {
        let host = WebAppHost(spec: AppSpec(title: "Keys", size: Vec2(100, 60), state: 0) { _, _ in el() })
        var seen: [WebKeyModifierState] = []
        host.onKeyModifierState = { seen.append($0) }
        let session = WebBrowserSession(host)
        let key = #"{"kind":"key","code":"KeyA","key":"a","capsLock":true,"numLock":true,"hyper":true}"#
        _ = session.send(Data(key.utf8), at: 0)
        #expect(host.keyModifierState == WebKeyModifierState(capsLock: true, numLock: true, hyper: true))
        _ = session.send(Data(key.utf8), at: 0.01)
        #expect(seen.count == 1, "an unchanged snapshot is not re-reported")
        _ = session.send(Data(#"{"kind":"focus","focused":false}"#.utf8), at: 0.02)
        #expect(host.keyModifierState == WebKeyModifierState())
        #expect(seen.count == 2)
    }

    // MARK: - File picker (658d9af5b) + dropped file metadata (bf28c3b5a)

    @Test("file dialog requests carry the dialog title for the picker's aria-label")
    func fileDialogTitle() throws {
        let bridge = WebFileDialogBridge(registry: WebFileRegistry())
        bridge.requestHandles(kind: .open, multiple: false, options: FileDialogOptions(title: "Pick an image").filter("Images", extensions: ["image/*"])) { _ in }
        let json = try #require(bridge.takeRequestsJSON())
        let requests = try JSONDecoder().decode([WebFileDialogRequest].self, from: json)
        #expect(requests.first?.title == "Pick an image")
        #expect(requests.first?.filters.first?.extensions == ["image/*"])
        let legacy = try JSONDecoder().decode(WebFileDialogRequest.self, from: Data(#"{"id":1,"kind":"open","multiple":true}"#.utf8))
        #expect(legacy.title == "" && legacy.fileName == "" && legacy.filters.isEmpty)
    }

    @Test("file descriptors decode without type/size and handles keep the browser MIME type and size")
    func fileDescriptorMetadata() throws {
        let bare = try JSONDecoder().decode(WebFileDescriptor.self, from: Data(#"{"id":3,"name":"a.txt"}"#.utf8))
        #expect(bare == WebFileDescriptor(id: 3, name: "a.txt"))
        let registry = WebFileRegistry()
        registry.register(id: 7, name: "p.png", mimeType: "image/png", size: 4) { _ in Data([1, 2, 3, 4]) }
        registry.register(id: 8, name: "x", size: 0) { _ in Data() }
        let handles = WebDrop.claimHandles([
            WebFileDescriptor(id: 7, name: "p.png", type: "image/png", size: 4),
            WebFileDescriptor(id: 8, name: "x"),
            WebFileDescriptor(id: 9, name: "unknown"),
        ], registry: registry)
        #expect(handles.map(\.name) == ["p.png", "x"])
        #expect(handles[0].webMimeType == "image/png" && handles[0].webSize == 4)
        #expect(handles[1].webMimeType == nil && handles[1].webSize == nil)
        #expect(try handles[0].readData() == Data([1, 2, 3, 4]))
        #expect(WebDrop.claimHandles([WebFileDescriptor(id: 7, name: "p.png")], registry: registry).isEmpty, "a handle is claimed once")
    }

    // MARK: - Canvas drop routing (bf28c3b5a)

    @Test("effectAllowed parsing, dropEffect formatting and the drop state word")
    func dropEffects() {
        #expect(WebDrop.parseEffectAllowed(nil) == [.copy, .move, .link])
        #expect(WebDrop.parseEffectAllowed("uninitialized") == [.copy, .move, .link])
        #expect(WebDrop.parseEffectAllowed("none") == [])
        #expect(WebDrop.parseEffectAllowed("copyMove") == [.copy, .move])
        #expect(WebDrop.parseEffectAllowed("linkMove") == [.link, .move])
        #expect(WebDrop.formatDropEffect(nil) == "none")
        #expect(WebDrop.formatDropEffect(.move) == "move")
        #expect(WebDrop.formatDropEffect(.link) == "link")
        #expect(WebDrop.formatDropEffect(.generic) == "copy")
        #expect(WebDrop.stateCode(effect: "link", claimed: true) == 11)
        #expect(WebDrop.stateCode(effect: "none", claimed: false) == 0)
    }

    @Test("drop events route through the host's routing and report effect and claim")
    func dropRouting() {
        @MainActor final class Probe: WebDropRouting {
            var overs: [(Vec2?, DragOperations)] = []
            var dropped: [String] = []
            var leaves = 0
            var webDropOperation: DragOperation? = .move
            func webDragOver(at point: Vec2?, mods: Mods, allowed: DragOperations, now: Double) -> Bool {
                overs.append((point, allowed)); return true
            }
            func webDragLeave(now: Double) { leaves += 1 }
            func webDrop(_ handles: [RuneFileHandle], at point: Vec2?, mods: Mods, allowed: DragOperations, now: Double) -> Bool {
                dropped = handles.map(\.name); return true
            }
        }
        let host = WebAppHost(spec: AppSpec(title: "Drop", size: Vec2(100, 60), state: 0) { _, _ in el() })
        let probe = Probe()
        host.dropRouting = probe
        let session = WebBrowserSession(host)
        _ = session.send(Data(#"{"kind":"file_drag_over","x":5,"y":6,"allowed":"copy","shift":true}"#.utf8), at: 0)
        #expect(probe.overs.count == 1 && probe.overs[0].0 == Vec2(5, 6) && probe.overs[0].1 == .copy)
        #expect(session.dropState() == WebDrop.stateCode(effect: "move", claimed: false))
        // A leave without an active runtime file drag is ignored.
        #expect(session.send(Data(#"{"kind":"file_drag_leave"}"#.utf8), at: 0.01) == false)
        WebFileRegistry.shared.register(id: 4242, name: "doc.pdf", mimeType: "application/pdf", size: 9) { _ in nil }
        _ = session.send(Data(#"{"kind":"file_drop","x":5,"y":6,"files":[{"id":4242,"name":"doc.pdf","type":"application/pdf","size":9}]}"#.utf8), at: 0.02)
        #expect(probe.dropped == ["doc.pdf"])
        #expect(session.dropState() == WebDrop.stateCode(effect: "none", claimed: true))
        WebFileRegistry.shared.release(id: 4242)
    }

    @Test("without handle drop targets the default routing leaves drops unclaimed for the field-paste fallback")
    func defaultDropRouting() throws {
        let host = WebAppHost(spec: AppSpec(title: "Drop", size: Vec2(100, 60), state: 0) { _, _ in el() })
        // A drag reaches the runtime's live file-drag state once the page has drawn.
        _ = try host.renderFrame(at: 0)
        // The browser's opaque handle drag (`drag_file_handles_with`) is over the window.
        _ = host.handleFileDrop(WebDropEvent(kind: .over, point: Vec2(10, 10)), at: 0)
        #expect(host.runtime.webFileDragActive)
        _ = host.handleFileDrop(WebDropEvent(kind: .drop, point: Vec2(10, 10)), at: 0.01)
        #expect(host.dropState & 8 == 0)
        #expect(host.runtime.webFileDragActive == false)
        // A handle drag that leaves ends the drag too (`file_drag_leave`).
        _ = host.handleFileDrop(WebDropEvent(kind: .over, point: Vec2(10, 10)), at: 0.02)
        #expect(host.runtime.webFileDragActive)
        #expect(host.handleFileDrop(WebDropEvent(kind: .leave, point: nil), at: 0.03))
        #expect(host.runtime.webFileDragActive == false)
    }

    // MARK: - keep_awake (38695c064)

    @Test("keep-awake queues acquire/release commands only on change and drains runtime requests")
    func keepAwakeCommands() {
        var lock = WebKeepAwake()
        let idle = lock.take()
        #expect(idle == -1)
        let first = lock.set(true)
        let again = lock.set(true)
        #expect(first && !again)
        let acquire = lock.take()
        let drained = lock.take()
        #expect(acquire == 1 && drained == -1)
        lock.set(false)
        let release = lock.take()
        #expect(release == 0)
        #expect(WebKeepAwake(wanted: true).pending == 1)

        let host = WebAppHost(spec: AppSpec(title: "Awake", size: Vec2(100, 60), state: 0) { _, _ in el() })
        var requests: [Bool?] = [true, nil, false]
        host.keepAwakeSource = { requests.isEmpty ? nil : requests.removeFirst() }
        #expect(host.takeKeepAwakeCommand() == 1)
        #expect(host.takeKeepAwakeCommand() == -1)
        #expect(host.takeKeepAwakeCommand() == 0)
        #expect(host.keepAwake.wanted == false)
    }

    // MARK: - Printing (26e7915b1, print/web.rs)

    @Test("web page CSS and HTML wrapping (print/tests.rs web_page_css_and_html_wrapping)")
    func webPageCSSAndHTMLWrapping() {
        // Letter landscape with uniform 18pt margins.
        let css = WebPrint.pageCSS(pageWidth: 792, pageHeight: 612, margins: .uniform(18))
        #expect(css.contains("@page { size: 792.00pt 612.00pt; margin: 18.00pt 18.00pt 18.00pt 18.00pt; }"))

        let fragment = WebPrint.htmlDocument("<p>Hi</p>", css: css, jobName: "Codes <A & B>")
        #expect(fragment.contains("<title>Codes &lt;A &amp; B&gt;</title>"))
        #expect(fragment.contains("<style data-rune-print>"))
        #expect(fragment.contains("<body><p>Hi</p></body>"))

        let doc = WebPrint.htmlDocument("<html><head><title>X</title></head><body>Y</body></html>", css: css, jobName: "Codes")
        #expect(doc.contains("<style data-rune-print>"))
        #expect(doc.contains("</head><body>Y</body>"))
        let upper = WebPrint.htmlDocument("<HTML><HEAD></HEAD>é</HTML>", css: "c", jobName: "")
        #expect(upper == "<HTML><HEAD><style data-rune-print>c</style></HEAD>é</HTML>")
        #expect(WebPrint.htmlDocument("<html><body>Z</body></html>", css: "c", jobName: "") == "<style data-rune-print>c</style><html><body>Z</body></html>")
        #expect(WebPrint.escapeHTML("\"'") == "&quot;&#39;")
    }

    @Test("print margins clamp so one point stays printable; jobs drain as JSON once")
    func printMarginsAndQueue() throws {
        let m = WebPrint.Margins(top: 400, right: 300, bottom: 400, left: 300).clamped(pageWidth: 101, pageHeight: 81)
        #expect(abs(m.left + m.right - 100) < 0.001 && abs(m.top + m.bottom - 80) < 0.001)
        #expect(WebPrint.Margins.uniform(10).clamped(pageWidth: 100, pageHeight: 100) == .uniform(10))

        let host = WebAppHost(spec: AppSpec(title: "Print", size: Vec2(100, 60), state: 0) { _, _ in el() })
        #expect(host.takePrintJobsJSON() == nil)
        host.enqueuePrint(.pdf(Data([0x25, 0x50]), title: "Codes"))
        host.printHTML("<p>Hi</p>", pageWidth: 612, pageHeight: 792, margins: .uniform(36), jobName: "Job")
        host.enqueuePrint(.pages([WebPrint.Page(width: 1, height: 1, rgba: Data([255, 0, 0, 255]))], css: "c", title: "<P>"))
        let json = try #require(host.takePrintJobsJSON())
        let jobs = try #require(try JSONSerialization.jsonObject(with: json) as? [[String: Any]])
        #expect(jobs.map { $0["kind"] as? String } == ["pdf", "html", "pages"])
        #expect(jobs[0]["pdf"] as? String == "JVA=")
        #expect((jobs[1]["html"] as? String)?.contains("<title>Job</title>") == true)
        #expect(jobs[2]["title"] as? String == "&lt;P&gt;")
        #expect(host.takePrintJobsJSON() == nil)
    }
}
