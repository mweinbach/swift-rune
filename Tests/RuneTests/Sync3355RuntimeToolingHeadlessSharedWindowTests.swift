import Foundation
import Testing
@testable import Rune

/// Upstream `b7c08e2ae` `crates/rune/src/tooling/headless/shared_window_tests.rs`: secondary
/// windows sharing app state (`App.sharedWindow`, `Tx.openSharedWindow`,
/// `AppHandle.openSharedWindow`, `SharedWindowSpec`, cross-window dirty/wake fan-out, per-window
/// focus, close/reopen, `--window KEY`, and `--desktop`).
@Suite("Sync3355 runtime tooling headless shared windows", .serialized)
struct Sync3355RuntimeToolingHeadlessSharedWindowTests {
    private static let red = Color(r: 1, g: 0, b: 0, a: 1)
    private static let green = Color(r: 0, g: 1, b: 0, a: 1)
    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)
    private static let yellow = Color(r: 1, g: 1, b: 0, a: 1)

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0
        var value: Int {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    private final class DropSpy {
        let drops: Counter
        init(_ drops: Counter) { self.drops = drops }
        deinit { drops.value += 1 }
    }

    private func tmpDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-shared-window-\(tag)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func pixel(_ frame: Frame, _ x: Int, _ y: Int) -> [UInt8] {
        let i = (y * frame.width + x) * 4
        return Array(frame.rgba[i..<(i + 4)])
    }

    private func treeObject(_ url: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func elementKeys(_ tree: [String: Any]) -> [String] {
        ((tree["elements"] as? [[String: Any]]) ?? []).compactMap { $0["key"] as? String }
    }

    @Test("shared_window_spec_is_send_even_for_non_send_state")
    func sharedWindowSpecIsSendEvenForNonSendState() {
        final class NotSendable { var value = 0 }
        func assertSendable<T: Sendable>(_: T.Type) {}
        assertSendable(SharedWindowSpec<NotSendable>.self)
    }

    private struct SyncState {
        var count = 0
        var note = "init"
        var spy: DropSpy
    }

    private static func viewA(_ s: SyncState, _: inout Cx<SyncState>) -> El<SyncState> {
        col().size(200, 120).children([
            el().key("a-count-\(s.count)").size(80, 30).onClick { (s: inout SyncState) in s.count += 1 },
            el().key("a-field").size(180, 30).focusable(true),
            text("A:\(s.note)").key("a-note"),
        ])
    }

    private static func viewB(_ s: SyncState, _: inout Cx<SyncState>) -> El<SyncState> {
        col().size(200, 120).children([
            el().key("b-count-\(s.count)").size(80, 30).onClick { (s: inout SyncState) in s.count += 10 },
            el().key("b-field").size(180, 30).focusable(true),
            text("B:\(s.note)").key("b-note"),
        ])
    }

    private func tap(_ rt: Runtime<SyncState>, _ key: String, at t: Double) throws {
        let p = try #require(rt.find(key), "no \(key)")
        rt.pointerDown(at: p, button: .primary, mods: .none, at: t)
        rt.pointerUp(at: p, button: .primary, mods: .none, at: t)
    }

    @Test("shared_window_state_syncs_wakes_peers_and_drops_secondary_cleanly")
    func sharedWindowStateSyncsWakesPeersAndDropsSecondaryCleanly() throws {
        let drops = Counter()
        let wakesA = Counter()
        let wakesB = Counter()
        let shared = SharedState<SyncState>()
        var rtA: Runtime<SyncState>? = Runtime(state: SyncState(spy: DropSpy(drops)), viewport: Vec2(200, 120), pixelScale: 1,
                                               systemDark: true, waker: Waker { wakesA.value += 1 }, onKey: nil, view: Self.viewA)
        rtA!.linkSharedState(shared, waker: Waker { wakesA.value += 1 })
        let specB = SharedWindowSpec<SyncState>("inspector", title: "Inspector", size: Vec2(200, 120), view: Self.viewB)
        var rtB: Runtime<SyncState>? = Runtime(state: shared.state!, viewport: Vec2(200, 120), pixelScale: 1,
                                               systemDark: true, waker: Waker(), onKey: nil, view: specB.view)
        rtB!.linkSharedState(shared, waker: Waker { wakesB.value += 1 })

        // Initial frame on both windows.
        rtA!.frame(at: 0)
        rtB!.frame(at: 0)
        #expect(rtA!.find("a-count-0") != nil)
        #expect(rtB!.find("b-count-0") != nil)
        #expect(wakesA.value == 0 && wakesB.value == 0)

        // Mutating the state in A wakes B and marks it stale; A does not wake itself.
        try tap(rtA!, "a-count-0", at: 1.0 / 60.0)
        rtA!.frame(at: 1.0 / 60.0)
        #expect(rtA!.find("a-count-1") != nil)
        #expect(wakesA.value == 0, "origin window does not self-wake")
        #expect(wakesB.value >= 1, "peer window wakes when A mutates the state")
        #expect(rtB!.isSharedStale, "peer window is immediately marked stale")

        // B's next frame shows count 1.
        rtB!.frame(at: 1.0 / 60.0)
        #expect(rtB!.find("b-count-1") != nil)
        #expect(!rtB!.isSharedStale)

        // Mutating in B wakes A, which shows 11 on its next frame.
        let wakesABefore = wakesA.value
        try tap(rtB!, "b-count-1", at: 2.0 / 60.0)
        rtB!.frame(at: 2.0 / 60.0)
        #expect(rtB!.find("b-count-11") != nil)
        #expect(wakesA.value > wakesABefore, "primary wakes when B mutates the state")
        #expect(rtA!.isSharedStale)
        rtA!.frame(at: 2.0 / 60.0)
        #expect(rtA!.find("a-count-11") != nil)

        // Each window keeps its own focus while both edit the shared note.
        rtA!.update(at: 3.0 / 60.0) { _, tx in tx.focus("a-field", ring: false) }
        rtA!.frame(at: 3.0 / 60.0)
        rtB!.update(at: 3.0 / 60.0) { _, tx in tx.focus("b-field", ring: false) }
        rtB!.frame(at: 3.0 / 60.0)
        rtB!.update(at: 4.0 / 60.0) { s, _ in s.note += "!" }
        rtB!.frame(at: 4.0 / 60.0)
        #expect(rtA!.focusedPath?.hasSuffix("a-field") == true, "Window A keeps its own focus: \(String(describing: rtA!.focusedPath))")
        #expect(rtB!.focusedPath?.hasSuffix("b-field") == true, "Window B keeps its own focus: \(String(describing: rtB!.focusedPath))")
        #expect(rtA!.isSharedStale, "the edit in B marks A stale")
        rtA!.frame(at: 4.0 / 60.0)
        #expect(rtA!.state.note == "init!")

        // Dropping B drops only B: the state lives on and A stops waking the old B.
        let wakesBBeforeDrop = wakesB.value
        rtB = nil
        #expect(drops.value == 0, "dropping the secondary window must not drop the shared state")
        #expect(shared.peerCount == 1)
        rtA!.update(at: 5.0 / 60.0) { s, _ in s.count += 100 }
        rtA!.frame(at: 5.0 / 60.0)
        #expect(rtA!.find("a-count-111") != nil)
        #expect(wakesB.value == wakesBBeforeDrop, "a dropped peer is unsubscribed and never woken again")

        // A new B over the same state immediately sees 111.
        let rtB2 = Runtime<SyncState>(state: shared.state!, viewport: Vec2(200, 120), pixelScale: 1, systemDark: true,
                                      waker: Waker(), onKey: nil, view: specB.view)
        rtB2.linkSharedState(shared, waker: Waker())
        rtB2.frame(at: 0)
        #expect(rtB2.find("b-count-111") != nil)
        rtA = nil
        withExtendedLifetime(rtB2) {}
    }

    private final class Seen: @unchecked Sendable {
        let main = Counter()
        let insp = Counter()
        init() {
            main.value = 999
            insp.value = 999
        }
    }

    private struct StartupState {
        var count = 0
        var seen: Seen
    }

    @Test("shared_window_startup_syncs_mutations_both_ways_in_headless")
    func sharedWindowStartupSyncsMutationsBothWaysInHeadless() throws {
        let dir = try tmpDir("startup")
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appendingPathComponent("inspector.json")
        let script = #"""
        [
            { "t": 0.05, "window": "main", "type": "tap", "key": "main-inc" },
            { "t": 0.15, "window": "inspector", "type": "tap", "key": "insp-inc" }
        ]
        """#
        let seen = Seen()
        var app = App(title: "Main App", size: Vec2(200, 120), state: StartupState(seen: seen)) { s, _ in
            s.seen.main.value = s.count
            let fill = s.count == 0 ? Self.red : (s.count == 1 ? Self.green : Self.blue)
            return el().key("main-inc").wFull().hFull().bg(fill).motion(.none).onClick { (s: inout StartupState) in s.count += 1 }
        }
        app.sharedWindow(SharedWindowSpec("inspector", title: "Inspector Panel", size: Vec2(140, 90)) { s, _ in
            s.seen.insp.value = s.count
            let fill = s.count == 0 ? Self.red : (s.count == 1 ? Self.green : Self.blue)
            return col().wFull().hFull().bg(fill).motion(.none).children([
                el().key("insp-inc").size(120, 40).onClick { (s: inout StartupState) in s.count += 10 },
                el().key("insp-count-\(s.count)").size(40, 20),
            ])
        })
        let out = try HeadlessRunner.run(app, args: ToolingArgs.parse([
            "--force-cpu", "--window", "inspector", "--script", script, "--at", "0.30", "--scale", "1",
            "--snap", dir.appendingPathComponent("inspector.png").path, "--tree", tree.path,
        ]))
        #expect(seen.main.value == 11, "main rebuilt and saw the inspector's mutation")
        #expect(seen.insp.value == 11, "inspector saw both mutations")
        #expect((out.finalFrame.width, out.finalFrame.height) == (140, 90), "snap uses the inspector's own viewport size")
        let px = pixel(out.finalFrame, 70, 45)
        #expect(px[2] > 245 && px[0] < 10 && px[1] < 10, "inspector shows blue after both mutations: \(px)")
        let json = try treeObject(tree)
        #expect(json["title"] as? String == "Inspector Panel")
        #expect(elementKeys(json).contains("insp-count-11"), "inspector tree has the updated state key: \(elementKeys(json))")
    }

    private final class Log: @unchecked Sendable {
        let opens = Counter()
        let closes = Counter()
        let finalMainCount = Counter()
        private let lock = NSLock()
        private var counts: [Int] = []
        func note(_ count: Int) {
            lock.withLock { if counts.last != count { counts.append(count) } }
        }
        var inspectorCounts: [Int] { lock.withLock { counts } }
    }

    private struct LifecycleState {
        var count = 0
        var log: Log
        var inspector: WindowHandle?
    }

    private static func inspectorSpec() -> SharedWindowSpec<LifecycleState> {
        SharedWindowSpec<LifecycleState>("inspector", title: "Detached Inspector", size: Vec2(120, 80)) { s, _ in
            s.log.note(s.count)
            return col().wFull().hFull().bg(Self.blue).children([
                el().key("insp-inc").size(80, 30).onClick { (s: inout LifecycleState) in s.count += 10 },
                el().key("insp-close").size(80, 30).onClick { (_: inout LifecycleState, tx: inout Tx) in tx.closeWindow() },
            ])
        }
        .onClose { s, _ in
            s.log.closes.value += 1
            s.count += 1
            s.inspector = nil
        }
    }

    @Test("shared_window_runtime_open_via_tx_close_and_reopen_in_headless")
    func sharedWindowRuntimeOpenViaTxCloseAndReopenInHeadless() throws {
        let dir = try tmpDir("tx-lifecycle")
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appendingPathComponent("main.json")
        let script = #"""
        [
            { "t": 0.05, "hold": 0.02, "window": "main", "type": "tap", "key": "open-insp" },
            { "t": 0.15, "hold": 0.02, "window": "main", "type": "tap", "key": "main-inc" },
            { "t": 0.25, "hold": 0.02, "window": "inspector", "type": "tap", "key": "insp-inc" },
            { "t": 0.35, "hold": 0.02, "window": "inspector", "type": "tap", "key": "insp-close" },
            { "t": 0.45, "hold": 0.02, "window": "main", "type": "tap", "key": "main-inc" },
            { "t": 0.55, "hold": 0.02, "window": "main", "type": "tap", "key": "open-insp" },
            { "t": 0.65, "hold": 0.02, "window": "inspector", "type": "tap", "key": "insp-inc" }
        ]
        """#
        let log = Log()
        let app = App(title: "Main", size: Vec2(160, 120), state: LifecycleState(log: log)) { s, _ in
            s.log.finalMainCount.value = s.count
            return col().wFull().hFull().bg(s.count == 23 ? Self.green : Self.red).motion(.none).children([
                el().key("open-insp").size(80, 30).onClick { (s: inout LifecycleState, tx: inout Tx) in
                    s.log.opens.value += 1
                    s.inspector = tx.openSharedWindow(Self.inspectorSpec())
                },
                el().key("main-inc").size(80, 30).onClick { (s: inout LifecycleState) in s.count += 1 },
                el().key("main-count-\(s.count)").size(80, 20),
            ])
        }
        let out = try HeadlessRunner.run(app, args: ToolingArgs.parse([
            "--force-cpu", "--script", script, "--at", "0.75", "--scale", "1",
            "--snap", dir.appendingPathComponent("main.png").path, "--tree", tree.path,
        ]))
        #expect(log.opens.value == 2, "inspector opened twice")
        #expect(log.closes.value == 1, "inspector onClose ran once")
        #expect(log.finalMainCount.value == 23, "main saw the full shared sequence: \(log.finalMainCount.value) opens \(log.opens.value) closes \(log.closes.value) counts \(log.inspectorCounts)")
        let counts = log.inspectorCounts
        #expect([1, 11, 13, 23].allSatisfy(counts.contains), "inspector saw live updates across open, close and reopen: \(counts)")
        let px = pixel(out.finalFrame, 140, 100)
        #expect(px[1] > 245 && px[0] < 10 && px[2] < 10, "main rendered green for count 23: \(px)")
        #expect(elementKeys(try treeObject(tree)).contains("main-count-23"))
    }

    private struct HandleState {
        var value = 0
    }

    @Test("shared_window_app_handle_open_and_update_syncs_peers")
    func sharedWindowAppHandleOpenAndUpdateSyncsPeers() throws {
        let dir = try tmpDir("handle")
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appendingPathComponent("inspector.json")
        let app = App(title: "Main", size: Vec2(120, 80), state: HandleState()) { s, _ in
            el().key("m-\(s.value)").wFull().hFull().bg(Self.red)
        }
        let handle = app.handle()
        handle.openSharedWindow(SharedWindowSpec("inspector", title: "Handle Inspector", size: Vec2(100, 60)) { s, _ in
            el().key("i-\(s.value)").wFull().hFull().bg(s.value == 42 ? Self.yellow : Self.blue)
        })
        handle.update { s, _ in s.value = 42 }
        let out = try HeadlessRunner.run(app, args: ToolingArgs.parse([
            "--force-cpu", "--window", "inspector", "--scale", "1",
            "--snap", dir.appendingPathComponent("inspector.png").path, "--tree", tree.path,
        ]))
        #expect((out.finalFrame.width, out.finalFrame.height) == (100, 60))
        let px = pixel(out.finalFrame, 50, 30)
        #expect(px[0] > 245 && px[1] > 245 && px[2] < 10, "inspector shows yellow after handle.update: \(px)")
        let json = try treeObject(tree)
        #expect(json["title"] as? String == "Handle Inspector")
        #expect(elementKeys(json).contains("i-42"), "inspector tree shows the handle.update value: \(elementKeys(json))")
    }

    private struct DeskState {
        var step = 0
    }

    @Test("shared_window_virtual_desktop_syncs_and_closes_cleanly")
    func sharedWindowVirtualDesktopSyncsAndClosesCleanly() throws {
        let dir = try tmpDir("desktop")
        defer { try? FileManager.default.removeItem(at: dir) }
        let backdrop = dir.appendingPathComponent("backdrop.png")
        var black = [UInt8](repeating: 0, count: 400 * 200 * 4)
        for i in stride(from: 3, to: black.count, by: 4) { black[i] = 255 }
        try Frame(width: 400, height: 200, rgba: black).writePNG(to: backdrop)
        let script = #"""
        [
            { "t": 0.05, "type": "tap", "key": "a-btn" },
            { "t": 0.15, "type": "tap", "key": "b-btn" }
        ]
        """#
        func fill(_ step: Int) -> Color { step == 0 ? Self.red : (step == 1 ? Self.green : Self.blue) }
        var app = App(title: "Main", size: Vec2(120, 100), state: DeskState()) { s, _ in
            el().key("a-btn").wFull().hFull().bg(fill(s.step)).motion(.none).onClick { (s: inout DeskState) in s.step = 1 }
        }.windowOptions(WindowOptions(borderless: true, position: (20, 40)))
        app.sharedWindow(SharedWindowSpec("inspector", title: "Inspector", size: Vec2(120, 100)) { s, _ in
            el().key("b-btn").wFull().hFull().bg(fill(s.step)).motion(.none).onClick { (s: inout DeskState) in s.step = 2 }
        }.options(WindowOptions(borderless: true, position: (220, 40))))
        let out = try HeadlessRunner.run(app, args: ToolingArgs.parse([
            "--force-cpu", "--desktop", backdrop.path, "--script", script, "--at", "0.25", "--scale", "1",
            "--snap", dir.appendingPathComponent("desktop.png").path,
        ]))
        let pxA = pixel(out.finalFrame, 80, 90)
        let pxB = pixel(out.finalFrame, 280, 90)
        #expect(pxA[2] > 240 && pxA[0] < 15 && pxA[1] < 15, "Window A reflects Window B's mutation: \(pxA)")
        #expect(pxB[2] > 240 && pxB[0] < 15 && pxB[1] < 15, "Window B reflects Window A's mutation: \(pxB)")
    }

    @Test("shared_window_flatten_and_validate_keys")
    func sharedWindowFlattenAndValidateKeys() throws {
        var app = App(title: "Main", size: Vec2(200, 120), state: 0) { _, _ in el() }
        app.sharedWindow(SharedWindowSpec("inspector", title: "Inspector", size: Vec2(120, 80)) { _, _ in el() })
        let flat = RuneMultiWindow.flatten([AppWindowSpec.fromApp("main", app).boxed()])
        #expect(flat.map(\.key) == ["main", "inspector"])
        #expect(!flat[0].isShared)
        #expect(flat[1].isShared)
        try RuneMultiWindow.validate(flat)

        var app2 = App(title: "Main", size: Vec2(200, 120), state: 0) { _, _ in el() }
        app2.sharedWindow(SharedWindowSpec("main", title: "Dup", size: Vec2(120, 80)) { _, _ in el() })
        let flat2 = RuneMultiWindow.flatten([AppWindowSpec.fromApp("main", app2).boxed()])
        #expect(throws: MultiWindowError.self, "a duplicate key between the primary and a shared window is rejected") {
            try RuneMultiWindow.validate(flat2)
        }
    }
}
