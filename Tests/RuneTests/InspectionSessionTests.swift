#if !os(WASI)
import Foundation
import RuneRef
import Testing
@testable import Rune

private typealias Row = [String: Any]

private final class Receipt: @unchecked Sendable {
    private let condition = NSCondition()
    private var bytes: Data?
    var ready: Bool { condition.withLock { bytes != nil } }

    func resolve(_ line: Data?) {
        condition.withLock {
            bytes = line
            condition.signal()
        }
    }

    func read() throws -> Row {
        condition.lock()
        let deadline = Date(timeIntervalSinceNow: 20)
        while bytes == nil && condition.wait(until: deadline) {}
        let value = bytes
        condition.unlock()
        let data = try #require(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? Row)
    }

    func result() throws -> Row {
        let row = try read()
        if let error = row["error"] as? Row { throw InspectionFailure(String(describing: error)) }
        return try #require(row["result"] as? Row)
    }

    func error(_ code: InspectionErrorCode) throws -> Row {
        let row = try read()
        let error = try #require(row["error"] as? Row)
        #expect(error["code"] as? Int == code.rawValue)
        return error["data"] as? Row ?? [:]
    }
}

private final class InspectionExample {
    let session: InspectionSession
    let runtime: Runtime<Int>
    let window: InspectionWindow
    var now: Double = 10

    init(headless: Bool = true, locked: Bool = false) {
        runtime = Runtime(state: 0, viewport: Vec2(120, 70), pixelScale: 1) { count, _ in
            let button: El<Int> = el().key("go").traceName("go").size(96, 30)
                .role(.button).label("Action").onClick { value, tx in value += 1; tx.commit() }
            return col().size(120, 70)
                .child(button)
                .child(text("count \(count)").key("count"))
                .child(text("HIDDEN_SECRET").secure().key("secret"))
        }
        session = .init(headless: headless, backgroundLocked: locked)
        window = .init(key: "main", target: runtime, inputDenied: false, headless: headless)
        session.register(window)
        present()
    }

    func present(at time: Double? = nil) {
        now = time ?? now
        _ = runtime.frame(at: window.timeForFrame(at: now))
        window.presented(at: now) {
            Frame(width: 120, height: 70, rgba: Array(repeating: 255, count: 120 * 70 * 4))
        }
        session.poll(at: now)
    }

    func send(_ method: String, _ fields: Row = [:]) throws -> Receipt {
        let line = InspectionWire.encode(["jsonrpc": "2.0", "id": 15, "method": method, "params": fields])
        guard case let .request(request) = InspectionParseResult.parse(line) else {
            throw InspectionFailure("could not parse \(String(decoding: line, as: UTF8.self))")
        }
        let receipt = Receipt()
        let reply = InspectionReply(id: request.id) { receipt.resolve($0) }
        session.dispatch(.init(request: request, reply: reply), at: now)
        return receipt
    }
}

@Suite("Inspection bridge")
struct InspectionSessionTests {
    @Test func scriptedResizeIsCumulativeFromOneLogicalOrigin() throws {
        for headless in [false, true] {
            let example = InspectionExample(headless: headless)
            defer { example.session.shutdown() }
            var requests: [Vec2] = []
            if !headless { example.window.onResize = { requests.append($0) } }
            example.runtime.setViewport(Vec2(400, 300), pixelScale: 2)
            let events: [Row] = [["type": "resize", "dw": 96, "dh": -54, "dur": 0.25]]
            _ = try example.send("input", ["events": events, "awaitFrame": false]).result()
            #expect(example.runtime.windowViewport() == Vec2(496, 246))
            #expect(example.runtime.pixelScale == 2)
            if !headless {
                #expect(requests.count > 2)
                #expect(requests.first == Vec2(400, 300))
                #expect(requests.last == Vec2(496, 246))
                #expect(requests.allSatisfy { (400...496).contains($0.x) && (246...300).contains($0.y) })
            }
            _ = try example.send("window.resize", ["width": 640, "height": 480, "awaitFrame": false]).result()
            #expect(example.window.resizeFrom == nil)
            #expect(example.window.pointer.resizeFrom == Vec2(640, 480))
            _ = try example.send("input", ["events": events, "awaitFrame": false]).result()
            #expect(example.runtime.windowViewport() == Vec2(736, 426))
        }
    }

    @Test func scriptedResizeLazilyAnchorsAndBoundsEachAxis() throws {
        let example = InspectionExample(headless: false)
        defer { example.session.shutdown() }
        let window = example.window
        example.runtime.setViewport(Vec2(300, 180), pixelScale: 1.5)
        window.resizeStep(dw: 10, dh: .nan)
        #expect(window.target.inspectSize == Vec2(310, 180))
        window.resizeStep(dw: .infinity, dh: -.infinity)
        #expect(window.target.inspectSize == Vec2(16_384, 1))
        window.resizeStep(dw: 40, dh: 30)
        #expect(window.target.inspectSize == Vec2(340, 210))
        let event: Row = ["type": "resize", "dw": 1e100, "dh": -1e100, "dur": 0.05]
        _ = try example.send("input", ["event": event, "awaitFrame": false]).result()
        #expect(window.resizeFrom == Vec2(340, 210))
        #expect(window.target.inspectSize == Vec2(16_384, 1))
        #expect(window.target.inspectScale == 1.5)
    }

    #if os(macOS) || os(Windows) || os(Linux)
    @Test @MainActor func nativeOverlayDialogStaysVirtualAndAddressableWhileSuspended() throws {
        let example = InspectionExample(headless: false)
        defer { example.session.shutdown() }
        let spec = OverlaySpec(name: "choose", size: Vec2(150, 60), makeState: { "" }) { _, _ in
            el().key("inspected-overlay").sizeFull()
        }.suspendDuringFileDialog(true)
        let panel = OverlayHandle<String>(pending: ())
        panel.fileDialogs.activity = DesktopDialogActivity()
        panel.connect(ConfiguredOverlay(spec: spec), to: .headless)
        panel.show()
        panel.attachOverlayInspectionIfNeeded(example.session)
        panel.update { _, tx in
            tx.openFile { (state: inout String, result, _) in
                if case .success(let url) = result { state = url?.path ?? "cancel" }
            }
        }
        _ = panel.runtime.frame(at: 1)
        panel.serviceOverlayFileDialogs(at: 1) { _, _ in
            Issue.record("The virtual picker must never start an OS dialog")
            return {}
        }
        example.session.drain(at: example.now)
        let rows = try #require(try example.send("windows").result()["windows"] as? [Row])
        #expect(rows.compactMap { $0["key"] as? String } == ["main", "choose"])
        let active = try #require(rows.last)
        #expect(active["overlay"] as? Bool == true)
        #expect(active["shown"] as? Bool == false && active["suspended"] as? Bool == true)
        let tree = try example.send("tree", ["window": "choose"]).result()
        #expect((tree["tree"] as? Row)?["fileDialog"] != nil)
        let event: Row = ["type": "file-dialog", "path": "/tmp/picked.txt"]
        _ = try example.send("input", ["window": "choose", "awaitFrame": false, "event": event]).result()
        panel.serviceOverlayFileDialogs(at: 2)
        _ = panel.runtime.frame(at: 2.1)
        #expect(panel.isVisible && !panel.fileDialogs.suspended)
        #expect(panel.runtime.state == "/tmp/picked.txt")
        #expect(panel.runtime.fileDialog == nil)

        let sibling = DesktopDialogActivity.Ticket(panel.fileDialogs.activity)
        panel.update { [weak panel] _, tx in
            tx.openFiles { (state: inout String, result, _) in
                if case .success(let paths?) = result {
                    state = (panel?.isVisible == true ? "shown " : "hidden ") + paths.joined(separator: ",")
                }
            }
        }
        panel.serviceOverlayFileDialogs(at: 3)
        let multi: Row = ["type": "file-dialog", "paths": ["/tmp/a", "/tmp/b"]]
        _ = try example.send("input", ["window": "choose", "awaitFrame": false, "event": multi]).result()
        panel.serviceOverlayFileDialogs(at: 4)
        #expect(!panel.isVisible && panel.fileDialogs.suspended)
        #expect(panel.runtime.state == "/tmp/picked.txt")
        sibling.end()
        panel.serviceOverlayFileDialogs(at: 5)
        #expect(panel.runtime.state == "shown /tmp/a,/tmp/b")
        #expect(!panel.runtime.hasOpenFilesDialog())
        panel.close()
        example.session.drain(at: example.now)
        #expect(example.session.window("choose") == nil)
    }
    #endif

    @Test func commandLineRoutingAndEnvironmentPrecedence() throws {
        var args = ToolingArgs.parse(["--inspect-socket", "from-cli"])
        try args.validate()
        #expect(!args.isHeadlessRequested)
        args.applyInspectionEnvironment(["RUNE_INSPECT_SOCKET": "other", "RUNE_INSPECT_BACKGROUND": "yes"], devTooling: true)
        #expect(args.inspectSocket == "from-cli")
        #expect(args.inspectBackground)
        var automatic = ToolingArgs.parse(["--realtime"])
        let env = ["RUNE_INSPECT_SOCKET": "stdin", "RUNE_INSPECT_BACKGROUND": "true"]
        automatic.applyInspectionEnvironment(env, devTooling: false)
        #expect(!automatic.isHeadlessRequested)
        automatic.applyInspectionEnvironment(env, devTooling: true)
        #expect(automatic.isHeadlessRequested && automatic.inspectBackground)
        try automatic.validate()
        for invalid in [
            ["--inspect-background"], ["--inspect-socket"], ["--inspect-socket", ""],
            ["--inspect-socket", "stdin", "--native", "--realtime"],
            ["--inspect-socket", "stdin", "--duration", "auto"],
            ["--inspect-socket", "stdin", "--snap", "file.png"],
            ["--inspect-socket", "stdin", "--script", "[]"],
        ] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parse(invalid).validate() }
        }
    }

    @Test func pointerLeavesAndOutOfBoundsMovementClearHover() throws {
        let example = InspectionExample()
        func input(_ event: Row) throws {
            _ = try example.send("input", ["event": event, "awaitFrame": false]).result()
            example.present()
        }
        try input(["type": "move", "key": "go"])
        #expect(example.runtime.hoveredKey == "go")
        try input(["type": "pointer-leave"])
        #expect(example.runtime.hoveredKey == nil)
        try input(["type": "move", "key": "go"])
        #expect(example.runtime.hoveredKey == "go")
        try input(["type": "move", "x": -40, "y": 10])
        #expect(example.runtime.hoveredKey == nil)
    }

    @Test func crossWindowPayloadSurvivesAcrossPacedHoversAndRelease() throws {
        let example = InspectionExample()
        let source = Runtime(state: [PayloadDragOutcome](), viewport: Vec2(120, 90)) { _, _ in
            el().key("src").size(115, 70).dragPayload(42)
                .onPayloadDragEnd { state, outcome, _ in state.append(outcome) }
        }
        let destination = Runtime(state: [Int](), viewport: Vec2(120, 90)) { _, _ in
            el().key("dst").size(80, 70).onPayloadDropAs(Int.self) { state, value, _, _ in state.append(value) }
        }
        let first = InspectionWindow(key: "source", target: source, inputDenied: false, headless: true)
        let second = InspectionWindow(key: "other", target: destination, inputDenied: false, headless: true)
        example.session.register(first)
        example.session.register(second)
        _ = source.frame(at: 0)
        _ = destination.frame(at: 0)
        first.presented(at: 0)
        second.presented(at: 0)
        let events: [Row] = [
            ["type": "down", "key": "src"],
            ["type": "move", "x": 90, "y": 20],
            ["type": "move", "key": "dst", "window": "other"],
        ]
        let hover = try example.send("input", ["window": "source", "awaitFrame": false, "events": events]).result()
        #expect(hover["window"] as? String == "other")
        #expect(first.redraw && second.redraw)
        _ = destination.frame(at: 0.01)
        _ = source.frame(at: 0.01)
        #expect(destination.isAppDragging() && !destination.ownsActiveAppDrag)
        _ = try example.send("input", ["window": "other", "awaitFrame": false, "event": ["type": "up"]]).result()
        _ = destination.frame(at: 0.02)
        _ = source.frame(at: 0.02)
        #expect(!destination.isAppDragging())
        #expect(destination.state == [42])
        #expect(source.state == [.dropped])
    }

    @Test func crossWindowFileDragAndErrorCleanup() throws {
        let example = InspectionExample()
        let file = URL(fileURLWithPath: "/tmp/demo.txt")
        let source = Runtime(state: [DragOutcome](), viewport: Vec2(120, 90)) { _, _ in
            var item = DragItem()
            item.files = [file]
            return el().key("src").size(100, 50).dragOut(item)
                .onDragOutEnd { state, outcome, _ in state.append(outcome) }
        }
        let destination = Runtime(state: [URL](), viewport: Vec2(120, 90)) { _, _ in
            el().key("zone").size(105, 80).onDropFiles { state, files, _ in state += files }
        }
        _ = source.frame(at: 0)
        _ = destination.frame(at: 0)
        example.session.register(.init(key: "source", target: source, inputDenied: false, headless: true))
        example.session.register(.init(key: "other", target: destination, inputDenied: false, headless: true))
        let begin: [Row] = [["type": "down", "key": "src"], ["type": "move", "x": 90, "y": 20]]
        let events = begin + [["window": "other", "type": "move", "key": "zone"], ["type": "up"]]
        _ = try example.send("input", ["window": "source", "awaitFrame": false, "events": events]).result()
        _ = destination.frame(at: 0.01)
        _ = source.frame(at: 0.01)
        #expect(destination.state == [file])
        #expect(source.state == [.copied])
        let bad = begin + [["window": "missing", "type": "up"]]
        _ = try example.send("input", ["window": "source", "events": bad]).error(.input)
        _ = source.frame(at: 0.02)
        #expect(source.state == [.copied, .cancelled])
        #expect(!source.dragEndsPending)
    }

    @Test(arguments: [false, true])
    func crossWindowDragDeliversTextWithOrWithoutFileRepresentation(dual: Bool) throws {
        let example = InspectionExample()
        let source = Runtime(state: [DragOutcome](), viewport: Vec2(120, 90)) { _, _ in
            var item = DragItem()
            item.text = "café ☕"
            if dual { item.files = [URL(fileURLWithPath: "/tmp/example.txt")] }
            return el().key("src").size(100, 50).dragOut(item)
                .onDragOutEnd { state, outcome, _ in state.append(outcome) }
        }
        let destination = Runtime(state: [String](), viewport: Vec2(120, 90)) { _, _ in
            el().key("zone").size(105, 80).onDropText { state, text, _ in state.append(text) }
        }
        _ = source.frame(at: 0)
        _ = destination.frame(at: 0)
        example.session.register(.init(key: "source", target: source, inputDenied: false, headless: true))
        example.session.register(.init(key: "other", target: destination, inputDenied: false, headless: true))
        let events: [Row] = [
            ["type": "down", "key": "src"], ["type": "move", "x": 90, "y": 20],
            ["window": "other", "type": "move", "key": "zone"], ["type": "up"],
        ]
        _ = try example.send("input", ["window": "source", "awaitFrame": false, "events": events]).result()
        _ = destination.frame(at: 0.01)
        _ = source.frame(at: 0.01)
        #expect(destination.state == ["café ☕"])
        #expect(source.state == [.copied])
    }

    @Test func helloDefaultWindowAndMissingKey() throws {
        let example = InspectionExample()
        let other = InspectionWindow(key: "private", target: Runtime(state: "testing") { _, _ in el() },
                                     inputDenied: true, headless: true)
        example.session.register(other)
        let hello = try example.send("hello").result()
        #expect(hello["methods"] as? [String] == RuneInspectionProtocol.methods)
        #expect(hello["runeRev"] as? String == RuneInspectionProtocol.runeRevision)
        #expect(hello["runeVersion"] as? String == RuneInspectionProtocol.runeVersion)
        #expect(hello["defaultWindow"] as? String == "main")
        #expect(hello["frame"] as? Int == 1)
        let windows = try #require(hello["windows"] as? [Row])
        #expect(windows.compactMap { $0["inputDenied"] as? Bool } == [false, true])
        let missing = try example.send("tree", ["window": "bad"]).error(.window)
        #expect(missing["windows"] as? [String] == ["main", "private"])
        other.finish()
        let remaining = try example.send("windows").result()
        #expect((remaining["windows"] as? [Row])?.count == 1)
        let selection = try example.send("find", ["role": "button"]).result()
        #expect((selection["match"] as? Row)?["key"] as? String == "go")
        #expect(example.window.frame == 1)
    }

    @Test func actionsAcknowledgeOnlyAfterPresentationAndRejectStaleGeneration() throws {
        let example = InspectionExample()
        let first = try example.send("tree").result()
        let revision = try #require(first["revision"] as? UInt64)
        let action: Row = ["key": "go", "action": "click", "revision": revision]
        let pending = try example.send("action", action)
        #expect(!pending.ready)
        #expect(example.runtime.state == 1)
        let second = try example.send("action", action).error(.staleRevision)
        #expect(second["pendingChanges"] as? Bool == true)
        example.present()
        let ack = try pending.result()
        #expect(ack["presented"] as? Bool == true)
        #expect(ack["newRevision"] as? UInt64 == example.runtime.commitCount)
        #expect(ack["frame"] as? Int == 2)
        let stale = try example.send("action", action).error(.staleRevision)
        #expect(stale["expectedRevision"] as? UInt64 == revision)
        let diff = try example.send("tree.diff", ["sinceRevision": revision]).result()
        #expect(diff["full"] as? Bool == false)
        #expect(diff["revision"] as? UInt64 == example.runtime.commitCount)
    }

    @Test func clockHoldsCoalescesAndResumesWithoutWallGap() throws {
        let example = InspectionExample()
        _ = try example.send("clock", ["advance": 0.1]).error(.clock)
        let held = try example.send("clock", ["mode": "virtual"]).result()
        #expect(held["t"] as? Double == 0)
        example.present(at: 15)
        #expect(example.runtime.currentTime == 0)
        let first = try example.send("clock", ["advance": 0.25])
        let second = try example.send("clock", ["advance": 0.75])
        #expect(!first.ready && !second.ready)
        example.present(at: 20)
        let a = try first.result(), b = try second.result()
        #expect(a["advanced"] as? Double == 0.25)
        #expect(b["t"] as? Double == 1)
        #expect(a["frame"] as? Int == b["frame"] as? Int)
        _ = try example.send("clock", ["advance": 50, "awaitFrame": false]).result()
        _ = try example.send("clock", ["advance": 50, "awaitFrame": false]).result()
        #expect(example.window.clock.pending == 60)
        example.now = 100
        _ = try example.send("clock", ["mode": "wall"]).result()
        example.present(at: 100.5)
        #expect(example.runtime.currentTime == 1.5)
    }

    @Test func denyInputPreflightsBeforeDispatchAndRespectsControls() throws {
        let example = InspectionExample()
        let other = InspectionWindow(key: "protected", target: Runtime(state: false) { _, _ in el() },
                                     inputDenied: true, headless: true)
        example.session.register(other)
        let events: [Row] = [["type": "tap", "key": "go"], ["window": "protected"], ["type": "move", "x": 4, "y": 5]]
        let denied = try example.send("input", ["events": events]).error(.inputDenied)
        #expect(denied["window"] as? String == "protected")
        example.present()
        #expect(example.runtime.state == 0)
        let control = try example.send("input", ["events": [["window": "protected"]]]).result()
        #expect(control["dispatched"] as? Int == 0)
        #expect(control["window"] as? String == "protected")
        _ = try example.send("action", ["window": "protected", "action": "click", "key": "go", "revision": 0])
            .error(.inputDenied)
    }

    @Test func nativePacingAndActivationGuards() throws {
        let example = InspectionExample(headless: false, locked: true)
        let other = InspectionWindow(key: "other", target: Runtime(state: false) { _, _ in el() },
                                     inputDenied: false, headless: false)
        example.session.register(other)
        let first = try example.send("window.foreground").error(.guardRequired)
        #expect(first["backgroundLocked"] as? Bool == true)
        var foreground = false
        example.window.foreground = { foreground = true }
        _ = try example.send("window.foreground", ["confirm": true]).result()
        #expect(foreground && !example.session.backgroundLocked)
        #expect(!example.window.backgroundLocked && other.backgroundLocked)
        _ = try example.send("window.foreground", ["window": "other"]).error(.guardRequired)
        _ = try example.send("window.foreground", ["window": "other", "confirm": true]).result()
        #expect(!other.backgroundLocked)
        let events: [Row] = [["type": "move", "t": 2, "x": 40, "y": 11], ["type": "move", "t": 3, "x": 45, "y": 13]]
        let pending = try example.send("input", ["events": events, "paced": true, "awaitFrame": false])
        #expect(!pending.ready && example.runtime.pointer()?.x == 40)
        example.session.drain(at: 10.5)
        #expect(!pending.ready && example.runtime.pointer()?.x == 40)
        example.session.drain(at: 11)
        let ack = try pending.result()
        #expect(ack["dispatched"] as? Int == 2)
        #expect(example.runtime.pointer()?.x == 45)
        let timeout = try example.send("input", ["events": events, "paced": true, "timeout": 0.3])
        example.session.drain(at: 10.4)
        #expect(try timeout.error(.timeout)["dispatched"] as? Int == 1)
    }

    @Test func waitDeadlineClosureAndQuitHandling() throws {
        let example = InspectionExample()
        let wait = try example.send("wait", ["frame": 2, "key": "go"])
        #expect(!wait.ready)
        example.present()
        #expect(try wait.result()["matched"] as? Bool == true)
        let instant = try example.send("wait", ["text": "HIDDEN_SECRET", "timeout": 0]).error(.timeout)
        #expect(instant["frame"] as? Int == 2)
        let slow = try example.send("wait", ["frame": 8, "timeout": 2])
        #expect(example.session.nextDeadline == 12)
        example.session.poll(at: 12)
        _ = try slow.error(.timeout)
        _ = try example.send("quit").error(.guardRequired)
        #expect(!example.session.quitting)
        let closing = try example.send("wait", ["frame": 12])
        example.window.finish()
        example.session.poll(at: 13)
        _ = try closing.error(.window)
        _ = try example.send("quit", ["confirm": true]).result()
        #expect(example.session.quitting)
    }

    @Test func boundedWaitAndShutdownReplies() throws {
        let example = InspectionExample()
        let pending = try (0..<RuneInspectionProtocol.maxPendingWaits).map { i in
            try example.send("wait", ["frame": 100 + i])
        }
        _ = try example.send("wait", ["frame": 99]).error(.overloaded)
        example.session.shutdown()
        for response in pending { _ = try response.error(.shutdown) }
    }

    @Test func appearanceResizeAndHeadlessForeground() throws {
        let example = InspectionExample()
        let patch = try example.send("window.appearance", ["scheme": "dark", "reduceMotion": true, "textScale": 2])
        let size = try example.send("window.resize", ["width": 309, "height": 123])
        example.present()
        #expect(try patch.result()["dark"] as? Bool == true)
        #expect(try size.result()["width"] as? Int == 309)
        #expect(example.runtime.systemDark && example.runtime.reducedMotion)
        #expect(example.runtime.viewport == Vec2(309, 123))
        let noForeground = try example.send("window.foreground").result()
        #expect(noForeground["headless"] as? Bool == true)
        #expect(noForeground["foreground"] as? Bool == false)
    }

    @Test func captureAndCropAreGuardedAndDoNotAdvanceRevision() throws {
        let example = InspectionExample()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = directory.appendingPathComponent("clip.png")
        let cap = directory.appendingPathComponent("clip.runecap")
        let revision = example.runtime.commitCount
        let snapshot = try example.send("snap", ["path": png.path, "rect": [3.2, 0.2, 4.2, 6.4]])
        #expect(!snapshot.ready)
        example.present()
        let ack = try snapshot.result()
        #expect(ack["width"] as? Int == 5)
        #expect(ack["height"] as? Int == 7)
        let bytes = try Data(contentsOf: png)
        #expect(Array(bytes.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
        #expect(example.runtime.commitCount == revision)
        let overwrite = try example.send("snap", ["path": png.path])
        example.present()
        _ = try overwrite.error(.capture)
        #expect(try Data(contentsOf: png) == bytes)
        let saved = try example.send("capture.save", ["path": cap.path, "buildId": "fixture"]).result()
        let decoded = try Runecap.read(from: cap)
        #expect(decoded.identity.buildID == "fixture")
        #expect(decoded.identity.windowLabel == nil)
        #expect(saved["exactReplaySupported"] as? Bool == false)
        #expect(!String(decoding: try Data(contentsOf: cap), as: UTF8.self).contains("HIDDEN_SECRET"))
    }

    @Test func recordingResizesAndUsesCreateOnlyArguments() throws {
        var bytes: [UInt8] = []
        let pixels = FramePixels(width: 2, height: 2, scale: 1, rgba: Array(1...16))
        InspectionRecorder.fit(pixels, width: 1, height: 3, into: &bytes)
        #expect(bytes == [1, 2, 3, 4, 9, 10, 11, 12, 0, 0, 0, 0])
        for format in InspectionRecordConfig.Format.allCases {
            let url = URL(fileURLWithPath: "/tmp/example.\(format.rawValue)")
            let config = InspectionRecordConfig(path: url.path, format: format)
            let command = try config.arguments(staged: url, width: 50, height: 36)
            #expect(command.contains("-n") && !command.contains("-y"))
            #expect(command.last == url.path)
            #expect(throws: InspectionFailure.self) {
                _ = try InspectionRecorder(window: "main", size: Vec2(4100, 4100), scale: 1, config: config, now: 0)
            }
        }
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test func recorderClipsAfterResizeAndRepeatsWhenHidden() throws {
        guard ToolingVideoEncoder.findFFmpegOnPath() != nil else { return }
        let example = InspectionExample()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = directory.appendingPathComponent("clip.mp4")
        let metadata = try example.send("record.start", ["path": video.path, "maxFrames": 3, "fps": 10]).result()
        #expect(metadata["recording"] as? Bool == true)
        _ = try example.send("record.start", ["path": video.path]).error(.recording)
        example.session.drain(at: 10)
        example.present(at: 10)
        example.window.visible = false
        example.session.drain(at: 10.15)
        example.window.visible = true
        example.session.drain(at: 10.3)
        example.window.presented(at: 10.3) { Frame(width: 15, height: 6, rgba: Array(repeating: 42, count: 360)) }
        let summary = try example.send("record.stop").result()
        #expect(summary["frames"] as? Int == 3)
        #expect(summary["repeatedFrames"] as? Int == 1)
        #expect(summary["capReason"] as? String == "maxFrames")
        let bytes = try Data(contentsOf: video)
        #expect(bytes.count == summary["bytes"] as? Int)
        #expect(bytes.count > 10)
        _ = try example.send("record.start", ["path": video.path]).error(.recording)
        #expect(try Data(contentsOf: video) == bytes)
    }
    #endif
}
#endif
