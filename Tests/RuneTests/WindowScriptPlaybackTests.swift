// crates/rune/src/window/host/window_script_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Wall-clock window scripts", .serialized)
struct WindowScriptPlaybackTests {
    private typealias Playback = WindowScriptPlayback
    private let created: UInt64 = 100_000_000_000
    private let start: UInt64 = 100_250_000_000

    private func script(_ json: String) throws -> Playback {
        Playback(events: try HeadlessRunner.parseScript(jsonData: Data(json.utf8)), createdNs: created)
    }

    private struct Seen {
        var keys: [Key] = []
        var keyStamps: [Double?] = []
        var wheels: [WheelEvent] = []
        var wheelStamps: [Double?] = []
        var drags: [Drag] = []
        var dragStamps: [Double?] = []
    }

    private func pad(live: Bool = true) -> Runtime<Seen> {
        let rt = Runtime(state: Seen(), viewport: Vec2(200, 200), onKey: { state, ev, tx in
            state.keys.append(ev.key)
            state.keyStamps.append(tx.inputTime())
            return true
        }) { _, _ in
            el().size(200, 200).key("pad")
                .onWheel { (s: inout Seen, event: WheelEvent, tx: inout Tx) -> Bool in
                    s.wheels.append(event)
                    s.wheelStamps.append(tx.inputTime())
                    return true
                }
                .onDrag { (s: inout Seen, d: inout Drag, tx: inout Tx) in
                    s.drags.append(d)
                    s.dragStamps.append(tx.inputTime())
                }
        }
        if live { rt.wallStart = 100 }
        rt.frame(at: 0)
        return rt
    }

    @Test @MainActor func namedWindowClaimsOnlyItsOwnScript() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let args = ToolingArgs.parse(["--window-script", path.path, "--window", "notes"])
        #expect(try Playback.open(args, key: "main") == nil)
        #expect(throws: ToolingError.self) { try Playback.open(args, key: "notes") }
        try Data("[]".utf8).write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        #expect(try Playback.open(args, key: "notes") != nil)
        let exact = ToolingArgs.parse(["--window-script", path.path, "--window", "caf\u{e9}"])
        #expect(try Playback.open(exact, key: "cafe\u{301}") == nil)
        #expect(try Playback.open(exact, key: "caf\u{e9}") != nil)
        #expect(!args.allowsAsyncSystemFallbacks)
        #expect(ToolingArgs().allowsAsyncSystemFallbacks)
    }

    @Test func onlyTheFirstDrawStartsTheClockAndIdleStepsSleep() throws {
        let rt = pad()
        let playback = try script("""
        [
          {"t":0,"type":"move","x":4,"y":4},
          {"t":0,"type":"mark","name":"moved"},
          {"t":0.2,"type":"move","x":6,"y":6}
        ]
        """)
        #expect(playback.delayMilliseconds(at: created) == 10_000)
        #expect(playback.nextDeadline == 110)
        #expect(playback.replay(at: start, in: rt) == Playback.Turn())
        #expect(playback.start(at: start))
        #expect(!playback.start(at: start + 10_000_000))
        #expect(playback.replay(at: start, in: rt) == Playback.Turn(lines: ["rune-mark moved 0 0.000"], ran: true))
        #expect(rt.pointer() == Vec2(4, 4))
        #expect(playback.delayMilliseconds(at: start + 1) == 200)
        #expect(playback.nextDeadline == 100.45)
        #expect(playback.replay(at: start + 199_999_999, in: rt) == Playback.Turn())
        #expect(playback.delayMilliseconds(at: start + 199_999_999) == 1)
        #expect(playback.replay(at: start + 250_000_000, in: rt) ==
                Playback.Turn(lines: ["rune-script-done 0.2 0.250"], ran: true))
        #expect(rt.pointer() == Vec2(6, 6))
        #expect(playback.replay(at: start + 300_000_000, in: rt) == Playback.Turn())
        #expect(playback.delayMilliseconds(at: start) == nil && playback.nextDeadline == nil)
    }

    @Test func noFrameTimeoutAndEmptyOrUnreachableScripts() throws {
        let rt = pad()
        let missing = try script("[]")
        #expect(missing.replay(at: created + 9_999_999_999, in: rt) == Playback.Turn())
        #expect(missing.replay(at: created + 10_000_000_000, in: rt).lines ==
                ["rune-script-error 0 10.000 no frame was drawn within 10 s: the script never started"])
        #expect(!missing.start(at: created + 11_000_000_000))
        #expect(missing.replay(at: .max, in: rt) == Playback.Turn())
        #expect(missing.nextDeadline == nil)

        let empty = try script("[]")
        empty.start(at: start)
        #expect(empty.nextDeadline == 100.25)
        #expect(empty.delayMilliseconds(at: start) == 0)
        #expect(empty.replay(at: start, in: rt) == Playback.Turn(lines: ["rune-script-done 0 0.000"]))
        #expect(empty.replay(at: start, in: rt) == Playback.Turn())

        // The JSON parser limits a script to one day. A programmatically
        // supplied event can still overflow an instant.
        let event = ScriptStep(t: 1e300, position: .xy(40, 50), action: .move)
        let unreachable = Playback(events: [event], createdNs: created)
        unreachable.start(at: start)
        #expect(unreachable.delayMilliseconds(at: start) == nil)
        #expect(unreachable.nextDeadline == nil)
        #expect(unreachable.replay(at: .max, in: rt) == Playback.Turn())
    }

    @Test func missingKeysAndPoolActionsStopBeforeFollowingSteps() throws {
        for (event, reason) in [
            (#"{"type":"move","key":"gone"}"#, #"no element with key "gone""#),
            (#"{"menu":"Edit/Copy"}"#, #"a window does not replay Menu("Edit/Copy")"#),
            (#"{"window":"other"}"#, #"a window does not replay SelectWindow("other")"#)
        ] {
            let rt = pad()
            let playback = try script(#"[\#(event),{"t":0.1,"type":"move","x":1,"y":1}]"#)
            playback.start(at: start)
            let turn = InputTime.withArrival(7.0) {
                let result = playback.replay(at: start + 1_000_000_000, in: rt)
                #expect(InputTime.arrival() == 7)
                return result
            }
            #expect(turn == Playback.Turn(lines: ["rune-script-error 0 1.000 \(reason)"]))
            #expect(playback.nextDeadline == nil)
            #expect(playback.replay(at: .max, in: rt) == Playback.Turn())
            #expect(rt.pointer() == nil)
        }
    }

    @Test func keyTargetsUseShownPartAndAwaitIsSkipped() throws {
        let rt = Runtime(state: 0, viewport: Vec2(100, 80)) { _, _ in
            el().sizeFull().child(el().key("btn").absolute(x: 80, y: 4).size(40, 20))
        }
        rt.frame(at: 0)
        let playback = try script(#"[{"t":0.1,"type":"move","key":"btn","wait_s":5}]"#)
        playback.start(at: start)
        let turn = playback.replay(at: start + 150_000_000, in: rt)
        #expect(turn == Playback.Turn(lines: ["rune-script-done 0.1 0.150"], ran: true))
        #expect(rt.pointer() == Vec2(90, 14))
    }

    @Test func stalledFrameRetainsWheelTimesMomentumAndKeyArrival() throws {
        let rt = pad()
        let playback = try script("""
        [
          {"t":0.050,"focus":false},
          {"t":0.060,"prefer":{"reduce_motion":true}},
          {"t":0.080,"type":"key","name":"Down"},
          {"t":0.100,"type":"wheel","x":50,"y":50,"dy":-40,"precise":false},
          {"t":0.150,"type":"wheel","dy":-40,"precise":false},
          {"t":0.400,"type":"wheel","dy":-40,"precise":false},
          {"t":0.420,"type":"wheel","dy":-12,"phase":"began","momentum":true},
          {"t":0.436,"type":"wheel","dy":-6,"phase":"moved","momentum":true,"time":42.5},
          {"t":0.452,"type":"wheel","dy":0,"phase":"ended","momentum":true}
        ]
        """)
        playback.start(at: start)
        let turn = playback.replay(at: start + 500_000_000, in: rt)
        #expect(turn == Playback.Turn(lines: ["rune-script-done 0.452 0.500"], ran: true))
        #expect(InputTime.arrival() == nil)
        rt.frame(at: 0.75)
        #expect(!rt.windowFocused)
        #expect(rt.state.keys == [.arrowDown])
        #expect(rt.state.keyStamps == [100.33])
        #expect(rt.state.wheels.map(\.phase) == [.changed, .changed, .changed, .began, .changed, .ended])
        #expect(rt.state.wheels.map(\.momentum) == [false, false, false, true, true, true])
        #expect(rt.state.wheelStamps == [100.35, 100.4, 100.65, 100.67, 100.686, 100.702])
        #expect(rt.state.wheels.allSatisfy { $0.x == 50 && $0.y == 50 })
        for (wheel, expected) in zip(rt.state.wheels, [0.35, 0.4, 0.65, 0.67, 42.5, 0.702]) {
            let time = try #require(wheel.time)
            #expect(abs(time - expected) < 1e-6)
        }
        #expect(!ScriptStep.Action.physical(.focusLost).stampsInputTime)
        #expect(!ScriptStep.Action.windowFocus(true).stampsInputTime)
        #expect(!ScriptStep.Action.prefer(.init()).stampsInputTime)
    }

    @Test func onlyHeadlessScriptedWheelsUseScriptSecondsWithoutWindowOffset() throws {
        let rt = pad(live: false)
        let playback = try script("""
        [
          {"t":0.20,"type":"scroll","x":20,"y":20,"dy":-20,"dur":0.01},
          {"t":0.25,"type":"wheel","dy":-10},
          {"t":0.28,"type":"wheel","dy":-5,"time":2.5}
        ]
        """)
        playback.start(at: start)
        _ = playback.replay(at: start + 300_000_000, in: rt)
        rt.frame(at: 0.3)
        #expect(rt.state.wheels.map(\.time) == [0.2 + 0.005, 0.2 + 0.01, 0.25, 2.5])
    }

    @Test func coalescedDragRetainsScheduledTimes() throws {
        let rt = pad()
        let playback = try script("""
        [
          {"t":0.000,"type":"down","x":20,"y":20},
          {"t":0.020,"type":"move","x":50,"y":20},
          {"t":0.050,"type":"move","x":90,"y":20},
          {"t":0.080,"type":"up","x":90,"y":20}
        ]
        """)
        playback.start(at: created + 100_000_000)
        #expect(playback.replay(at: created + 600_000_000, in: rt).ran)
        #expect(InputTime.arrival() == nil)
        rt.frame(at: 0.6)
        #expect(rt.state.drags.map(\.phase) == [.down, .move, .move, .up])
        #expect(rt.state.dragStamps == [100.1, 100.12, 100.15, 100.18])
        for (drag, time) in zip(rt.state.drags, [0.10, 0.12, 0.15, 0.18]) {
            #expect(abs(drag.time - time) < 1e-6)
        }
    }

    @Test func dragTargetsAreCachedOnlyUntilRelease() throws {
        let rt = Runtime(state: [Vec2](), viewport: Vec2(200, 200)) { _, _ in
            func item(_ key: String, _ x: Float, _ y: Float) -> El<[Vec2]> {
                el().key(key).absolute(x: x, y: y).size(20, 20)
                    .onDrag { (s: inout [Vec2], d: inout Drag, _: inout Tx) in
                        if d.phase == .up { s.append(d.window) }
                    }
            }
            return el().sizeFull().child(item("a", 0, 0)).child(item("b", 100, 40)).child(item("c", 40, 120))
        }
        rt.frame(at: 0)
        let playback = try script("""
        [
          {"t":0,"type":"drag","key":"a","to":"b","dur":0.02},
          {"t":0.1,"type":"drag","key":"b","to":"c","dur":0.02}
        ]
        """)
        playback.start(at: start)
        let turn = playback.replay(at: start + 500_000_000, in: rt)
        #expect(turn.ran)
        #expect(turn.lines.first?.hasPrefix("rune-script-done ") == true)
        #expect(rt.state == [Vec2(110, 50), Vec2(50, 130)])
    }
}
