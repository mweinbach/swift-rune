import Testing
@testable import Rune

@MainActor
@Suite("Android physical keyboard and TV remote")
struct AndroidPhysicalKeyboardTests {
    @Test func punctuationKeepsUnmodifiedLayoutAndPhysicalPosition() throws {
        let rows: [(Int32, Character, Character, PhysicalKeyCode)] = [
            (55, ",", "<", .comma), (70, "=", "+", .equal), (69, "-", "_", .minus),
            (71, "[", "{", .bracketLeft), (72, "]", "}", .bracketRight), (56, ".", ">", .period),
            (76, "/", "?", .slash), (74, ";", ":", .semicolon), (75, "'", "\"", .quote),
            (73, "\\", "|", .backslash), (68, "`", "~", .backquote)
        ]
        for (code, plain, shifted, position) in rows {
            let base = Int32(try #require(plain.asciiValue))
            for typed in [0, 0x1f, Int32(try #require(shifted.asciiValue))] {
                let mapped = try #require(AndroidInput.mapKeyEvent(
                    keyCode: code, metaState: 0x1001, unicodeChar: typed, unmodifiedChar: base))
                #expect(mapped.key == .rune(.command(shifted)))
                #expect(mapped.mods == Mods(shift: true, ctrl: true, cmd: true))
                #expect(mapped.base == plain)
                #expect(mapped.physical == position)
            }
        }
        let remapped = try #require(AndroidInput.mapKeyEvent(
            keyCode: AndroidKeyCode.rightBracket, metaState: 0x1001, unicodeChar: 0, unmodifiedChar: 43))
        #expect(remapped.key == .rune(.command("+")))
        #expect(remapped.physical == .bracketRight && remapped.base == "+")
        let foreign = try #require(AndroidInput.mapKeyEvent(
            keyCode: 50, metaState: 0x1000, unicodeChar: 0, unmodifiedChar: 0x041c))
        #expect(foreign.physical == .keyV && foreign.base == "м")
        #expect(foreign.key == .rune(.command("v")))
        #expect(AndroidInput.mapKeyEvent(keyCode: 4, metaState: 0, unicodeChar: 0, unmodifiedChar: 0) == nil)
    }

    @Test func androidTVColdLaunchMovesAndRepeatsOnlyOnce() throws {
        func tile(_ key: String) -> El<[String]> {
            el().size(120, 60).key(key).focusable().onClick { state, _ in state.append(key) }
        }
        let runtime = Runtime(state: [String](), viewport: Vec2(480, 320)) { _, cx in
            cx.pressOnReturn()
            return col().size(400, 240).gap(16).directionalFocus()
                .child(row().gap(16).child(tile("a")).child(tile("b")))
                .child(row().gap(16).child(tile("c")).child(tile("d")))
        }
        runtime.setKeyPlatform(.linux)
        _ = runtime.frame(at: 0)
        #expect(runtime.focusedKey == nil)
        func send(_ code: Int32, at time: Double, repeated: Bool = false) throws {
            let mapped = try #require(AndroidInput.mapKeyEvent(
                keyCode: code, metaState: 0, unicodeChar: 0, unmodifiedChar: 0))
            _ = AndroidInput.applyTextInput(.keyDown(event: mapped, repeat: repeated), to: runtime, at: time)
            _ = runtime.frame(at: time)
        }
        try send(AndroidKeyCode.dpadDown, at: 0.1)
        #expect(runtime.focusedKey == "a")
        try send(AndroidKeyCode.dpadRight, at: 0.2)
        #expect(runtime.focusedKey == "b")
        try send(AndroidKeyCode.dpadDown, at: 0.3)
        #expect(runtime.focusedKey == "d")
        try send(AndroidKeyCode.dpadCenter, at: 0.4)
        try send(AndroidKeyCode.dpadCenter, at: 0.5, repeated: true)
        #expect(runtime.state == ["d"])
    }

    private struct ChordLog: Equatable {
        let key: Key
        let position: PhysicalKeyCode?
        let base: Character?
        var repeated = false
        var matches: [String] = []
    }

    private struct Model {
        var down: [ChordLog] = []
        var up: [ChordLog] = []
        var physical: [PhysicalInput] = []
    }

    @Test func surfacePreservesPhysicalBaseAcrossRepeatsAndReleases() throws {
        let specs = ["mod+comma", "mod+shift+comma", "mod+plus", "mod+shift+plus", "mod+=",
                     "mod+shift+=", "mod+minus", "mod+shift+minus", "mod+space", "mod+shift+space"]
        let app = App(title: "Keyboard", size: Vec2(240, 180), state: Model()) { _, _ in
            el().sizeFull().key("target").focusable().autofocus()
                .onPhysicalInput { state, edge, _ in state.physical.append(edge); return false }
                .onKeyUp { state, event, tx in
                    state.up.append(ChordLog(key: event.key, position: tx.physicalKey(), base: tx.keyBase()))
                    return true
                }
        }.onKey { state, event, tx in
            let matches = specs.filter { Keybind<Void>.new($0).matchesTx(event, tx, on: .linux) }
            state.down.append(ChordLog(key: event.key, position: tx.physicalKey(), base: tx.keyBase(),
                                       repeated: tx.keyRepeat(), matches: matches))
            return true
        }
        let host = AndroidSurfaceHost(app: app)
        host.runtime.setKeyPlatform(.linux)
        host.attachToWindow()
        defer { host.dispose() }
        host.setVisible(true)
        host.surfaceChanged(width: 240, height: 180, density: 1, isNightMode: false)
        _ = try host.stepFrame(width: 240, height: 180, density: 1, isDark: false)
        func dispatch(_ code: Int32, _ base: UInt32, shift: Bool = true, repeatCount: Int32 = 0) {
            let meta: Int32 = shift ? 0x1001 : 0x1000
            #expect(host.dispatchKey(.init(action: .down, keyCode: code, metaState: meta,
                                           repeatCount: repeatCount, unmodifiedChar: base)))
        }
        func release(_ code: Int32) {
            #expect(host.dispatchKey(.init(action: .up, keyCode: code, metaState: 0)))
        }
        dispatch(55, 44)
        dispatch(55, 0, repeatCount: 1)
        release(55)
        dispatch(55, 44, shift: false)
        release(55)
        dispatch(70, 61)
        release(70)
        dispatch(69, 45)
        release(69)
        dispatch(72, 43)
        release(72)
        dispatch(62, 32)
        release(62)
        let state = host.runtime.state
        #expect(state.down == [
            .init(key: .command("<"), position: .comma, base: ",", matches: ["mod+shift+comma"]),
            .init(key: .command("<"), position: .comma, base: ",", repeated: true, matches: ["mod+shift+comma"]),
            .init(key: .command(","), position: .comma, base: ",", matches: ["mod+comma"]),
            .init(key: .command("+"), position: .equal, base: "=", matches: ["mod+plus", "mod+shift+plus", "mod+shift+="]),
            .init(key: .command("_"), position: .minus, base: "-", matches: ["mod+shift+minus"]),
            .init(key: .command("+"), position: .bracketRight, base: "+", matches: ["mod+shift+plus"]),
            .init(key: .text(" "), position: .space, base: " ", matches: ["mod+shift+space"])
        ])
        #expect(state.up.count == 6)
        #expect(state.up.first == ChordLog(key: .command("<"), position: .comma, base: ","))
        #expect(state.up.contains(ChordLog(key: .command("+"), position: .bracketRight, base: "+")))
        #expect(state.physical.count == 13)
        #expect(!host.dispatchKey(.init(action: .up, keyCode: AndroidKeyCode.mediaPlayPause)))
    }
}
