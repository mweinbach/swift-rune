// crates/rune/src/tooling/{parser_tests,script,events,eased_input}.rs
import Foundation
import Testing
@testable import Rune

@Suite("Script parsing and runtime input", .serialized)
struct ScriptParserParityTests {
    @Test func characterKeysRequireExactlyOneUnicodeScalar() {
        #expect(keyFromDom("🦀") == .text("🦀"))
        #expect(keyFromDom("é") == .text("é"))
        #expect(keyFromDom("e\u{301}") == nil)
        #expect(keyFromDom("👨‍👩‍👧‍👧") == nil)
        #expect(keyFromDom("") == nil)
        #expect(keyFromDom(String(repeating: "x", count: 8192)) == nil)
    }

    private func parse(_ json: String) throws -> [ScriptStep] {
        try HeadlessRunner.parseScript(jsonData: Data(json.utf8))
    }

    @Test func waitsPrecedeKeyedFileHoverClicksAndWheel() throws {
        let steps = try parse(#"""
        [
          {"t":0.8,"wait_s":2,"drop_files":{"paths":["a.png"],"key":"zone"}},
          {"t":0.5,"type":"wheel","key":"list","dy":-40,"wait_s":1},
          {"t":0.2,"type":"tap","key":"submit","wait_s":3.5},
          {"t":1.0,"type":"tap","key":"no-wait"},
          {"t":1.2,"type":"tap","key":"zero-wait","wait_s":0},
          {"t":1.4,"type":"tap","x":10,"y":20,"wait_s":5}
        ]
        """#)
        let waits = steps.filter { if case .awaitKey = $0.action { true } else { false } }
        #expect(waits.map(\.t) == [0.2, 0.5, 0.8])
        #expect(waits.map(\.action) == [
            .awaitKey(key: "submit", waitS: 3.5), .awaitKey(key: "list", waitS: 1), .awaitKey(key: "zone", waitS: 2)
        ])
        try #require(steps.count == 19)
        #expect(steps[1].position == .key("submit"))
        #expect(steps[1].action == .move)
        #expect(steps[5].action == .move)
        #expect(steps[5].position == .key("list"))
        let urls = [URL(fileURLWithPath: "a.png")]
        #expect(steps[8].action == .dragFiles(urls))
        #expect(steps[9].action == .dropFiles(urls))
        #expect(steps[8].t == steps[9].t)
        #expect(steps[8].position == .key("zone"))
        #expect(steps[9].position == .key("zone"))
        let events = HeadlessRunner.headlessEvents(from: steps)
        #expect(events[0].event == .awaitKey(key: "submit", waitS: 3.5))
    }

    @Test func characterTypingUsesUnicodeScalarsAndEnforcesExpansionLimit() throws {
        let clusters = "e\u{301}🇨🇦"
        let events: [[String: Any]] = [["type": "type", "text": clusters, "every": 0.125]]
        #expect(throws: ToolingError.self) {
            try HeadlessRunner.parseScript(items: events, maxEvents: 3, allowFileIO: false)
        }
        let parsed = try HeadlessRunner.parseScript(items: events, maxEvents: 4, allowFileIO: false)
        #expect(parsed.map(\.t) == [0.0, 0.125, 0.25, 0.375])
        #expect(parsed.map(\.action) == clusters.unicodeScalars.map {
            .keyDown(KeyEvent(key: .text(String($0)), mods: .none))
        })
        #expect(throws: ToolingError.self) {
            try HeadlessRunner.parseScript(
                items: [["type": "drag", "dur": 600.0]], maxEvents: 500, allowFileIO: false)
        }
        #expect(throws: ToolingError.self) {
            try HeadlessRunner.parseScript(
                items: [["type": "tap", "window": "side"]], maxEvents: 3, allowFileIO: false)
        }
    }

    @Test func scriptedImePreservesComposingBytesAndSelectsText() throws {
        let parsed = try parse(#"""
        [
          {"type":"ime","preedit":"a字","cursor":[4,4],"clauses":[[0,1],[1,4,true],[8,0,true]]},
          {"type":"ime","preedit":"a","cursor":[1,0]},
          {"type":"ime","commit":"字"},
          {"type":"ime","select":[1,4]},
          {"type":"ime","cancel":true}
        ]
        """#)
        let first = ImePreedit(text: "a字", cursorUTF8: 4..<4, clauses: [
            ImeClause(utf8Range: 0..<1, isTarget: false), ImeClause(utf8Range: 1..<4, isTarget: true)
        ])
        let second = ImePreedit(text: "a", cursorUTF8: nil, clauses: [])
        #expect(parsed.map(\.action) == [
            .ime(.preedit(first)), .ime(.preedit(second)), .ime(.commit("字")), .ime(.select(1..<4)), .ime(.cancel)
        ])
    }

    @Test func secondaryButtonsAndOtherKeysPreserveModifiersAndOrder() throws {
        let steps = try parse(#"""
        [
          {"type":"secondary-down","at":[10,20],"shift":true},
          {"type":"secondary-up","at":[10,20],"shift":true},
          {"type":"secondary-click","hold":0.125,"key":"menu"},
          {"type":"key","name":"a","repeat":true},
          {"type":"key-up","name":"a"}
        ]
        """#)
        let shift = Mods(shift: true)
        let a = KeyEvent(key: .text("a"), mods: .none)
        #expect(steps.map(\.action) == [
            .down(.secondary, shift), .up(.secondary, shift), .down(.secondary, .none),
            .keyRepeat(a), .keyUp(a), .up(.secondary, .none)
        ])
        #expect(steps.first?.position == .xy(10, 20))
        #expect(steps.last?.position == .key("menu"))
        #expect(steps.last?.t == 0.125)
    }

    @Test func malformedEventsReportErrors() {
        for raw in [
            #"{"type":"key","name":"a","code":"unknown-code"}"#, #"{"type":"mark"}"#,
            #"{"type":"shortcut"}"#, #"{"type":"ime"}"#, #"{"type":"ime","select":[-1,0]}"#,
            #"{"type":"ime","select":[1,0]}"#, #"{"type":"menu-pick"}"#,
            #"{"type":"tap","button":"neither"}"#, #"{"type":"wheel","phase":"stopped"}"#,
            #"{"type":"wheel","time":true}"#, #"{"type":"wheel","momentum":1}"#,
            #"{"type":"wheel","time":-1}"#, #"{"window":""}"#, #"{"focus_key":"x","ring":0}"#,
            #"{"physical":"unknown-code"}"#, #"{"drag_files":{"paths":["x"]}}"#,
            #"{"drop_files":{"at":[0,0],"paths":[1]}}"#, #"{"type":"drag","to":"a","dy":1}"#
        ] {
            #expect(throws: ToolingError.self, "\(raw)") { try parse("[\(raw)]") }
        }
    }

    @Test func wheelsUseTheScriptClockAndRetainExplicitTimestamps() throws {
        struct Seen {
            var wheels: [WheelEvent] = []
            var stamps: [Double?] = []
        }
        let runtime = Runtime<Seen>(state: Seen(), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().key("reader").size(200, 200).onWheel { state, event, tx in
                state.wheels.append(event)
                state.stamps.append(tx.inputTime())
                return true
            }
        }
        _ = runtime.frame(at: 1)
        let point = Vec2(50, 50)
        runtime.scriptWheel(.init(dy: -10), at: point, now: 1)
        runtime.scriptScroll(dx: 0, dy: -15, at: point, now: 1, scriptTime: 0.512)
        let steps = try parse(#"""
        [
          {"t":0.100,"type":"wheel","x":50,"y":50,"dy":-40,"precise":false},
          {"t":0.150,"type":"wheel","dy":-40,"precise":false},
          {"t":0.400,"type":"wheel","dy":-40,"precise":false},
          {"t":0.420,"type":"wheel","dy":-12,"phase":"began","momentum":true},
          {"t":0.436,"type":"wheel","dy":-6,"phase":"moved","momentum":true,"time":9.25},
          {"t":0.452,"type":"wheel","dy":0,"phase":"ended","momentum":true}
        ]
        """#)
        var pointer = ScriptPointer(resizeFrom: runtime.viewport)
        for step in steps {
            let location = try pointer.point(in: runtime, step)
            pointer.input(in: runtime, step, at: location, scale: 1, scriptTime: step.t)
        }
        let state = runtime.state
        #expect(state.wheels.map(\.time) == [1, 0.512, 0.100, 0.150, 0.400, 0.420, 9.25, 0.452])
        #expect(state.wheels.map(\.momentum) == [false, false, false, false, false, true, true, true])
        #expect(state.wheels.suffix(3).map(\.phase) == [.began, .changed, .ended])
        #expect(state.stamps.allSatisfy { $0 == nil })
    }

    @Test func virtualPressAndKeyCannotInventAnArrivalOrHideTheNativeOne() throws {
        let rt = Runtime<[Double?]>(state: [], viewport: Vec2(120, 80), pixelScale: 1) { _, _ in
            el().sizeFull().key("button").focusable().autofocus()
                .onPress { state, tx in state.append(tx.inputTime()) }
                .onKey { state, _, tx in state.append(tx.inputTime()); return true }
        }
        _ = rt.frame(at: 3)
        var pointer = ScriptPointer(resizeFrom: rt.viewport)
        let steps = try parse(#"[{"type":"tap","key":"button"},{"type":"key","name":"a","t":1}]"#)
        func run() throws {
            for step in steps {
                let point = try pointer.point(in: rt, step)
                pointer.input(in: rt, step, at: point, scale: 1, scriptTime: step.t)
            }
        }
        try run()
        #expect(rt.state == [nil, nil])
        try InputTime.withArrival(7.75) { try run() }
        #expect(rt.state == [nil, nil, 7.75, 7.75])
        _ = rt.keyDown(KeyEvent(key: .text("b")), at: 4)
        #expect(rt.state.last == 4)
    }

    @Test func programmaticGrabReceivesOnlyRawDeltas() throws {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(90, 60), pixelScale: 1) { _, _ in
            el().size(90, 60).pointerLock { value, _, _ in value += 1 }
        }
        _ = runtime.frame(at: 0)
        runtime.setPointerLockPolicy(.immediate)
        runtime.setPointerMode(.locked(), at: 0)
        runtime.reportAppliedPointerMode(.locked(), at: 0)
        let steps = try parse(#"""
        [
          {"type":"pointer-motion","dx":3,"dy":4},
          {"type":"pointer-motion","dx":1,"dy":-1}
        ]
        """#)
        var pointer = ScriptPointer(resizeFrom: runtime.viewport)
        for step in steps {
            pointer.input(in: runtime, step, at: .zero, scale: 1)
        }
        #expect(runtime.takeRawPointerMotion() == Vec2(4, 3))
        #expect(runtime.takeRawPointerMotion() == .zero)
        #expect(runtime.state == 0)
    }
}
