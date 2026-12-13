import Rune
import RuneKit
import Testing

@MainActor
@Suite("Shortcut proposal, validation and registration")
struct HeadlessShortcutTests {
    private struct Model {
        var recorder = ShortcutRecorderState(shortcut: ShortcutChord(key: "k", modifiers: .control))
        var slot: ShortcutRecorderState? = .init()
        var events: [String] = []
        var disabled = false
        var removeInValidation = false
        var removeOnChange = false
    }
    private typealias Recorder = Headless.ShortcutRecorder<Model>

    private func key(
        _ code: PhysicalKeyCode, _ mods: Mods = .none, pressed: Bool = true, repeating: Bool = false
    ) -> PhysicalInput {
        .key(key: code, mods: mods, pressed: pressed, repeat: repeating)
    }

    private func chord(_ key: String) -> ShortcutChord {
        ShortcutChord(key: key, modifiers: .control)
    }

    @Test func captureRejectPreviewCancelAndSwallow() {
        var state = ShortcutRecorderState()
        let ctrl = Mods(ctrl: true)
        func step(_ event: PhysicalInput, _ expected: ShortcutStep, allow: Bool = false, disabled: Bool = false) {
            let action = state.stepPhysical(event, disabled: disabled, allowUnmodified: allow)
            #expect(action == expected)
        }
        step(key(.keyA), .pass)
        step(.focusLost, .pass)
        state.begin()
        step(.modifiers(ctrl), .consumed)
        #expect(state.heldModifiers == .control)
        #expect(state.keycaps == ShortcutModifiers.control.keycaps)
        step(key(.keyA), .consumed)
        #expect(state.error == .missingModifier)
        #expect(state.refused == ShortcutChord(key: "a"))
        #expect(state.keycaps == ["A"])
        step(key(.keyA, repeating: true), .consumed)
        step(key(.keyA, pressed: false), .consumed)
        #expect(state.rejection != nil)
        step(.modifiers(ctrl), .consumed)
        #expect(state.rejection == nil && state.refused == nil)
        step(key(.keyA), .propose(ShortcutChord(key: "a")), allow: true)
        state.finishValidation(ShortcutChord(key: "a"), result: .failure(.message("Reserved by app")))
        step(key(.keyA, pressed: false), .consumed)
        #expect(state.error == nil && state.shortcutError == nil)
        #expect(state.rejection == .message("Reserved by app"))
        step(key(.escape), .consumed)
        #expect(!state.isRecording && state.isSwallowing)
        step(key(.keyZ), .pass)
        step(key(.escape, repeating: true), .consumed)
        step(key(.escape, pressed: false), .consumed)
        step(key(.escape), .pass)
        state.begin()
        step(key(.keyX, ctrl), .pass, disabled: true)
        #expect(state.isRecording)
        step(.focusLost, .consumed, disabled: true)
        #expect(state.phase == .idle)
    }

    @Test func modifiedEscapeAndBackspaceAreBindable() throws {
        let ctrl = Mods(ctrl: true)
        var state = ShortcutRecorderState(shortcut: chord("k"))
        state.begin()
        var step = state.stepPhysical(key(.keyK, ctrl))
        #expect(step == .consumed && !state.isRecording)
        state.markUnregistered()
        state.begin()
        step = state.stepPhysical(key(.keyK, ctrl))
        #expect(step == .propose(chord("k")))
        state.finishChange(chord("k"), result: .success(()))
        #expect(!state.unregistered)
        for (code, name) in [(PhysicalKeyCode.escape, "escape"), (.backspace, "backspace"), (.delete, "delete")] {
            state.begin()
            step = state.stepPhysical(key(code, ctrl))
            #expect(step == .propose(chord(name)))
            state.finishChange(chord(name), result: .success(()))
            #expect(state.shortcut == chord(name) && !state.isRecording)
        }
        state.begin()
        step = state.stepPhysical(key(.backspace))
        #expect(step == .propose(nil))
        state.finishChange(nil, result: .success(()))
        #expect(state.shortcut == nil && state.isSwallowing)
        state.begin()
        step = state.stepPhysical(key(.backspace))
        #expect(step == .consumed && !state.isRecording)
        state.begin()
        for code in [PhysicalKeyCode.fn, .fnLock, .superLeft, .shiftLeft, .altRight, .controlRight] {
            step = state.stepPhysical(key(code))
            #expect(step == .consumed && state.isRecording && state.rejection == nil)
        }
        step = state.stepPhysical(key(.hyper, ctrl))
        #expect(step == .consumed && state.error == .invalidKey && state.refused == nil)
        for code in PhysicalKeyCode.allCases {
            guard let parsed = try? ParsedShortcut.fromPhysicalKey(code, mods: ctrl) else { continue }
            #expect(try ShortcutChord(parsed).parsedShortcut() == parsed)
        }
    }

    @Test func rawRejectionDetailsAndMessages() {
        let next = chord("q")
        var state = ShortcutRecorderState()
        state.begin()
        state.finishChange(next, result: .failure(.conflict(existingId: "search")))
        #expect(state.error == .conflict)
        #expect(state.shortcutError == .conflict(existingId: "search"))
        #expect(state.rejection == .error(.conflict(existingId: "search")))
        #expect(state.refusedChord == next)
        #expect(shortcutErrorMessage(.invalidAccelerator(""), nil) == "That key can't be part of a shortcut.")
        #expect(shortcutErrorMessage(.permissionDenied, nil) == "The shortcut couldn't be cleared.")
        #expect(shortcutRejectionMessage(.message(" \t"), ShortcutChord(key: "j"), on: .linux) == "Add Ctrl, Alt or Super.")
        #expect(shortcutRejectionMessage(.message("  Reserved  "), next) == "  Reserved  ")
        #expect(shortcutErrorMessage(.conflict(existingId: "a"), next, on: .linux) == "Ctrl+Q is already in use.")
        #expect(shortcutErrorMessage(.unsupported, next) == "This desktop doesn't support global shortcuts.")
        #expect(shortcutErrorMessage(.permissionDenied, next, on: .linux) == "Permission to use Ctrl+Q was declined.")
        #expect(shortcutErrorMessage(.notRunning, next, on: .linux) == "Ctrl+Q couldn't be registered.")
    }

    private final class Driver {
        let rt: Runtime<Model>
        var time = 0.0
        init(_ make: @escaping (Model) -> El<Model>) {
            rt = Runtime(state: Model(), viewport: Vec2(400, 190)) { state, _ in
                col().sizeFull().child(make(state))
            }
            frame()
        }
        func next() -> Double { time += 0.02; return time }
        func frame() { _ = rt.frame(at: next()) }
        func press() throws {
            let point = try rt.findClickPoint("shortcut")
            rt.pointerDown(at: point, at: next())
            rt.pointerUp(at: point, at: next())
            frame()
        }
        @discardableResult func send(_ input: PhysicalInput) -> Bool {
            let consumed = rt.physicalInput(input, at: next())
            frame()
            return consumed
        }
    }

    @Test func lifecycleCapturesAndPairing() throws {
        let d = Driver { model in
            var group: El<Model> = col()
            let control = Recorder("shortcut", model.recorder, row().size(160, 32), \.recorder)
                .label("Quick open").placeholders("Empty", "Capture").recordingDescription("Enter keys")
                .onBegin { state, _ in state.events.append("begin") }
                .onCancel { state, _ in state.events.append("cancel") }
                .onValidate { state, value, _ in
                    state.events.append("validate")
                    if value?.key == "q" { return .failure(.message("Reserved")) }
                    return .success(())
                }
                .onChange { state, value, _ in
                    state.events.append("change")
                    if value?.key == "j" { return .failure(.conflict(existingId: "app")) }
                    return .success(())
                }
                .disabled(model.disabled).build()
            group = group.child(control)
            if let rejection = model.recorder.rejection {
                let alert = shortcutRejectionMessage(rejection, model.recorder.refused)
                group = group.child(Recorder.errorAlert(text(alert)))
            }
            return group
        }
        let ctrl = Mods(ctrl: true)
        try d.press()
        try d.press()
        #expect(d.rt.state.events == ["begin"])
        #expect(d.rt.state.recorder.isRecording)
        d.send(key(.keyQ, ctrl))
        #expect(d.rt.state.events == ["begin", "validate"])
        #expect(d.rt.state.recorder.rejection == .message("Reserved"))
        #expect(d.rt.element(byKey: "error")?.role == .alert)
        #expect(d.rt.element(byKey: "error")?.text == "Reserved")
        d.send(key(.keyJ, ctrl))
        #expect(d.rt.state.events.suffix(2) == ["validate", "change"])
        #expect(d.rt.state.recorder.error == .conflict)
        d.send(key(.keyT, ctrl))
        #expect(d.rt.state.recorder.shortcut == chord("t"))
        #expect(d.rt.state.events == ["begin", "validate", "validate", "change", "validate", "change"])
        #expect(d.rt.element(byKey: "error") == nil)
        let swallowed = d.send(key(.keyT, ctrl, repeating: true))
        #expect(swallowed)
        d.send(key(.keyT, pressed: false))
        try d.press()
        d.send(key(.keyT, ctrl))
        #expect(d.rt.state.events.suffix(2) == ["begin", "cancel"])
        try d.press()
        d.send(key(.escape))
        #expect(d.rt.state.events.suffix(2) == ["begin", "cancel"])
        try d.press()
        d.send(.focusLost)
        d.send(.focusLost)
        #expect(d.rt.state.events.suffix(2) == ["begin", "cancel"])
        try d.press()
        d.rt.update(at: d.next()) { state, _ in state.disabled = true }
        d.frame()
        d.send(.focusLost)
        #expect(d.rt.state.events.suffix(2) == ["begin", "cancel"])
        #expect(!d.rt.state.recorder.isRecording)
    }

    @Test func optionalEditorCanDisappearAndMismatchedOwnerPasses() throws {
        func build() -> El<Model> {
            Recorder.withOptionalLens("shortcut", .init(), row().size(100, 32), \.slot)
                .onBeginHandler(TxHandler { (s: inout Model) in s.events.append("start") })
                .onValidateHandler(.init { (s: inout Model, _, _) in
                    s.events.append("validate")
                    if s.removeInValidation { s.slot = nil }
                    return .success(())
                })
                .onChangeHandler(.init { (s: inout Model, _, _) in
                    s.events.append("change")
                    if s.removeOnChange { s.slot = nil }
                    return .success(())
                })
                .intoErased().build()
        }
        let el = build()
        var tx = Tx()
        for validation in [true, false] {
            var state = Model(removeInValidation: validation, removeOnChange: !validation)
            el.handlers.onPress?.call(&state, &tx)
            #expect(state.slot?.isRecording == true)
            let consumed = el.handlers.onPhysicalInput?(&state, key(.keyA, Mods(ctrl: true)), &tx)
            #expect(consumed == true && state.slot == nil)
            #expect(state.events == ["start", "validate", "change"])
            let passed = el.handlers.onPhysicalInput?(&state, key(.keyB, Mods(ctrl: true)), &tx)
            #expect(passed == false)
            el.handlers.onPress?.call(&state, &tx)
            #expect(state.slot == nil && state.events.count == 3)
        }
        let wrong = Headless.ErasedShortcutRecorder<Int>.withOptionalLens("input", .init(), row(),
            .init(ifPresent: \Model.slot)).onBegin { count, _ in count += 1 }.build()
        var count = 0
        wrong.handlers.onPress?.call(&count, &tx)
        let handled = wrong.handlers.onPhysicalInput?(&count, key(.keyA, Mods(ctrl: true)), &tx)
        #expect(handled == false && count == 0)
    }

    @Test func decorationUsesThePreviewAndNoHandlersStillCommits() {
        var model = Model()
        model.recorder.begin()
        _ = model.recorder.stepPhysical(.modifiers(Mods(ctrl: true)))
        let control = Recorder("shortcut", model.recorder, row(), \.recorder).label("Find").build()
        #expect(control.role == .button && control.focusable && control.a11yLabel == "Find")
        #expect(control.a11yValue == ShortcutModifiers.control.keycaps.joined(separator: " "))
        #expect(control.a11yDescription == DEFAULT_RECORDING_DESCRIPTION)
        var tx = Tx()
        let handled = control.handlers.onPhysicalInput?(&model, key(.keyN, Mods(ctrl: true)), &tx)
        #expect(handled == true && model.recorder.shortcut == chord("n") && model.events.isEmpty)
        let plain = Recorder("empty", .init(), row(), \.recorder).placeholders("Start", "Press").disabled().build()
        #expect(plain.a11yLabel == "Start" && !plain.focusable && plain.handlers.onPress == nil)
    }
}
