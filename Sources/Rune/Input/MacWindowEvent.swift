// AppKit virtual-key positions, independent of the current keyboard layout.
import Foundation

enum MacWindowEvent {
    static let positions: [UInt16: PhysicalKeyCode] = [
        0: .keyA, 1: .keyS, 2: .keyD, 3: .keyF, 4: .keyH, 5: .keyG, 6: .keyZ,
        7: .keyX, 8: .keyC, 9: .keyV, 10: .intlBackslash, 11: .keyB, 12: .keyQ,
        13: .keyW, 14: .keyE, 15: .keyR, 16: .keyY, 17: .keyT, 18: .digit1,
        19: .digit2, 20: .digit3, 21: .digit4, 22: .digit6, 23: .digit5, 24: .equal,
        25: .digit9, 26: .digit7, 27: .minus, 28: .digit8, 29: .digit0, 30: .bracketRight,
        31: .keyO, 32: .keyU, 33: .bracketLeft, 34: .keyI, 35: .keyP, 36: .enter,
        37: .keyL, 38: .keyJ, 39: .quote, 40: .keyK, 41: .semicolon, 42: .backslash,
        43: .comma, 44: .slash, 45: .keyN, 46: .keyM, 47: .period, 48: .tab,
        49: .space, 50: .backquote, 51: .backspace, 53: .escape, 54: .superRight,
        55: .superLeft, 56: .shiftLeft, 57: .capsLock, 58: .altLeft, 59: .controlLeft,
        60: .shiftRight, 61: .altRight, 62: .controlRight, 63: .fn, 64: .f17,
        65: .numpadDecimal, 67: .numpadMultiply, 69: .numpadAdd, 71: .numpadClear,
        72: .audioVolumeUp, 73: .audioVolumeDown, 74: .audioVolumeMute, 75: .numpadDivide,
        76: .numpadEnter, 78: .numpadSubtract, 79: .f18, 80: .f19, 81: .numpadEqual,
        82: .numpad0, 83: .numpad1, 84: .numpad2, 85: .numpad3, 86: .numpad4,
        87: .numpad5, 88: .numpad6, 89: .numpad7, 90: .f20, 91: .numpad8, 92: .numpad9,
        93: .intlYen, 94: .intlRo, 95: .numpadComma, 96: .f5, 97: .f6, 98: .f7, 99: .f3,
        100: .f8, 101: .f9, 102: .lang2, 103: .f11, 104: .lang1, 105: .f13, 106: .f16,
        107: .f14, 109: .f10, 110: .contextMenu, 111: .f12, 113: .f15, 114: .insert,
        115: .home, 116: .pageUp, 117: .delete, 118: .f4, 119: .end, 120: .f2,
        121: .pageDown, 122: .f1, 123: .arrowLeft, 124: .arrowRight, 125: .arrowDown, 126: .arrowUp,
    ]

    static func rawKey(
        code: UInt16, key: Key?, characters: String?, unmodified: String?,
        pressed: Bool, isRepeat: Bool, mods: Mods
    ) -> RawKeyEvent {
        let position = positions[code]
        let unknown = NativeKeyCode.macOS(code)
        let physical = position.map(PhysicalKey.code) ?? .unidentified(unknown)
        let logical: LogicalKey
        let base: LogicalKey
        if let key, case .named(let name) = LogicalKey(key) {
            base = .named(name)
            logical = base
        } else {
            base = unmodified.flatMap { $0.isEmpty ? nil : .character($0) } ?? .unidentified(unknown)
            if let characters, !characters.isEmpty {
                logical = .character(characters)
            } else if characters == "" && position != nil {
                logical = .dead(nil)
            } else {
                logical = key.map(LogicalKey.init) ?? .unidentified(unknown)
            }
        }
        let text = if !pressed { nil as String? }
            else if base == .named("Space") { RawKeyEvent.typedText(characters, fallback: " ") }
            else { logical.typedText }
        let consumed = RawKeyEvent.consumedModifiers(windows: false, mods: mods, text: text,
                                                      unmodified: base.unmodifiedText)
        return RawKeyEvent(physicalKey: physical, logicalKey: logical, keyWithoutModifiers: base,
                           location: position?.windowKeyLocation ?? .standard, pressed: pressed,
                           isRepeat: isRepeat, text: text, mods: mods, consumedMods: consumed)
    }

    static func ime(_ event: ImeEvent) -> WindowEvent {
        switch event {
        case .enabled: .ime(.enabled)
        case .disabled: .ime(.disabled)
        case .preedit(let text, let cursor, let clauses):
            .ime(.preedit(ImePreedit(text: text, cursorUTF8: cursor, clauses: clauses)))
        case .commit(let text): .ime(.commit(text))
        case .select(let selection): .ime(.select(selection))
        }
    }

    // The dragged edge moves while its opposite remains fixed, including
    // when the native size limits clamp the result. AppKit's y axis is up.
    static func resize(
        _ frame: CGRect, edge: ResizeEdge, delta: CGPoint, minSize: CGSize, maxSize: CGSize
    ) -> CGRect {
        let west = edge == .west || edge == .northWest || edge == .southWest
        let east = edge == .east || edge == .northEast || edge == .southEast
        let south = edge == .south || edge == .southWest || edge == .southEast
        let north = edge == .north || edge == .northWest || edge == .northEast
        let width = west || east
            ? max(minSize.width, min(maxSize.width, frame.width + (west ? -delta.x : delta.x))) : frame.width
        let height = south || north
            ? max(minSize.height, min(maxSize.height, frame.height + (south ? -delta.y : delta.y))) : frame.height
        return CGRect(x: west ? frame.maxX - width : frame.minX, y: south ? frame.maxY - height : frame.minY,
                      width: width, height: height)
    }
}

#if os(macOS)
import AppKit

extension MacWindowEvent {
    @MainActor static func rawKey(_ event: NSEvent) -> RawKeyEvent {
        let mods = MacOSKeyMapper.mods(for: event)
        if event.type == .flagsChanged {
            let mapped = MacOSKeyMapper.modifierKeyEvent(keyCode: event.keyCode, flags: event.modifierFlags)
            let pressed = if case .modifier(_, let down) = mapped?.event.key { down }
                else { event.modifierFlags.contains(.capsLock) }
            return rawKey(code: event.keyCode, key: event.keyCode == 57 ? .capsLock : mapped?.event.key, characters: nil, unmodified: nil,
                          pressed: pressed, isRepeat: false, mods: mods)
        }

        // Control-C must carry the layout's "c", even when AppKit returned ETX.
        let chars = mods.ctrl ? event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
                              : event.characters
        return rawKey(code: event.keyCode, key: MacOSKeyMapper.makeKeyEvent(from: event)?.key,
                      characters: chars, unmodified: event.characters(byApplyingModifiers: []),
                      pressed: event.type == .keyDown, isRepeat: event.type == .keyDown && event.isARepeat, mods: mods)
    }

    @MainActor static func map(_ event: NSEvent, in view: NSView) -> WindowEvent? {
        let mods = MacOSKeyMapper.mods(for: event)
        func gesturePhase() -> GesturePhase {
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) { return .began }
            if event.phase.contains(.ended) { return .ended }
            if event.phase.contains(.cancelled) { return .cancelled }
            return .changed
        }
        switch event.type {
        case .keyDown, .keyUp, .flagsChanged:
            return .key(rawKey(event))
        case .mouseEntered: return .pointerEntered(mods: mods)
        case .mouseExited: return .pointerLeft(mods: mods)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let p = view.convert(event.locationInWindow, from: nil)
            let physical = view.convertToBacking(p)
            return .pointerMoved(x: Float(p.x), y: Float(p.y), physicalX: physical.x, physicalY: physical.y, mods: mods)
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            let p = view.convert(event.locationInWindow, from: nil)
            let down = event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown
            return .pointerButton(button: .fromAppKit(buttonNumber: event.buttonNumber), pressed: down,
                                  position: Vec2(Float(p.x), Float(p.y)), mods: mods)
        case .scrollWheel:
            let dx = Float(event.scrollingDeltaX), dy = Float(event.scrollingDeltaY)
            let delta: WheelDelta = event.hasPreciseScrollingDeltas ? .points(dx: dx, dy: dy) : .lines(dx: dx, dy: dy)
            return .wheel(delta: delta, phase: WheelDistance.appKitPhase(touch: event.phase, momentum: event.momentumPhase),
                          mods: mods)
        case .magnify:
            return .pinchGesture(delta: Double(event.magnification), phase: gesturePhase(), mods: mods)
        case .rotate:
            return .rotationGesture(delta: Float(event.rotation), phase: gesturePhase(), mods: mods)
        case .smartMagnify:
            return .doubleTapGesture(mods: mods)
        default: return nil
        }
    }

    @MainActor static func dragResize(_ window: NSWindow, edge: ResizeEdge, event: NSEvent) -> Bool {
        guard window.styleMask.contains(.resizable), !window.styleMask.contains(.fullScreen) else { return false }
        let start = window.convertPoint(toScreen: event.locationInWindow)
        let frame = window.frame
        while window.isVisible, let next = NSApp.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true
        ) {
            let location = NSEvent.mouseLocation
            let delta = CGPoint(x: location.x - start.x, y: location.y - start.y)
            let rect = resize(frame, edge: edge, delta: delta, minSize: window.minSize, maxSize: window.maxSize)
            if rect != window.frame { window.setFrame(rect, display: true) }
            if next.type == .leftMouseUp { break }
        }
        return true
    }
}

/// A shared window can use a different State from the app's primary window.
@MainActor protocol MacWindowInputTarget: MacEdrTarget {
    var observesWindowEvents: Bool { get }
    func hasPointerMap() -> Bool
    func mapWindowPoint(_ point: Vec2) -> Vec2?
    func dispatchMappedHostButton(
        at point: Vec2?, button: PointerButton, pressed: Bool, mods: Mods,
        controlClickIsSecondary: Bool, at now: Double
    ) -> Bool
    func unmappedWheel(_ phase: GesturePhase, cancelled: Bool, now: Double) -> Bool
    func observePointerLeave(at now: Double) -> Bool
    var modifierKeysEnabled: Bool { get }
    func magnify(_ ev: MagnifyEvent, at point: Vec2, now: Double) -> Bool
    func rotate(_ ev: RotateEvent, at point: Vec2, now: Double) -> Bool
    func smartMagnify(at point: Vec2, now: Double) -> Bool
    func runWindowEvent(_ event: WindowEvent, at now: Double?) -> WindowEventOutcome
    func takeTitlebarAction() -> TitlebarAction?
    func beginTitlebarToggle()
    func endTitlebarToggle(_ until: Double)
    func takeResizeAction() -> ResizeEdge?
    func cancelPointer(at now: Double)
    func physicalInput(_ event: PhysicalInput, fallbackKey: KeyEvent?, baseChar: Character?,
                       editingCommands: KeyCommands, at now: Double) -> Bool
    func dispatchEditCommands(_ commands: KeyCommands, at now: Double) -> Bool
    func dispatchImeEvent(_ event: ImeEvent, recordReleaseGuard: Bool, at now: Double?,
                          hostArrival: Bool, replacement: Range<Int>?) -> Bool
}

extension Runtime: MacWindowInputTarget {
    @MainActor var observesWindowEvents: Bool { onWindowEvent != nil }
}

@MainActor protocol MacWindowInputView: AnyObject where Self: NSView {
    var windowInputTarget: (any MacWindowInputTarget)? { get }
    var windowScript: MacWindowScript? { get }
    var terminalGpuFailure: Bool { get }
    var activatingMouseEvent: Int? { get set }
    func synchronizeWindowInput(shell: Bool) -> Bool
    func windowInputTime() -> Double
    func requestRender()
}

extension MacWindowInputView {
    /// The app's raw window hook observes unprojected positions first.
    /// Convert once, after interception and before hit testing or click routing.
    func mappedInputPoint(_ event: NSEvent) -> Vec2? {
        let point = convert(event.locationInWindow, from: nil)
        return windowInputTarget?.mapWindowPoint(Vec2(Float(point.x), Float(point.y)))
    }

    func dispatchMacButton(_ event: NSEvent, at point: Vec2?, button: PointerButton, pressed: Bool) {
        _ = windowInputTarget?.dispatchMappedHostButton(
            at: point, button: button, pressed: pressed, mods: MacOSKeyMapper.mods(for: event),
            controlClickIsSecondary: true, at: windowInputTime()
        )
    }

    func withMouseActivation(_ event: NSEvent, _ body: () -> Void) {
        let activation: PressActivation = activatingMouseEvent == event.eventNumber ? .activating : .ordinary
        activatingMouseEvent = nil
        PressActivations.$platform.withValue(activation, operation: body)
    }

    func handleWindowDrag(_ event: NSEvent) {
        guard let window, let target = windowInputTarget else { return }
        let titlebar = target.takeTitlebarAction()
        let edge = target.takeResizeAction()
        guard event.type == .leftMouseDown else { return }
        switch titlebar {
        case .drag:
            window.performDrag(with: event)
            target.cancelPointer(at: windowInputTime())
        case .doubleClick:
            target.beginTitlebarToggle()
            _ = RuneMacWindowConfig.titlebarDoubleClick(window)
            target.endTitlebarToggle(windowInputTime())
        case nil:
            if let edge, MacWindowEvent.dragResize(window, edge: edge, event: event) {
                target.cancelPointer(at: windowInputTime())
            }
        }
    }

    func dispatchWindowModifier(_ input: PhysicalInput, at now: Double) -> Bool {
        guard let target = windowInputTarget else { return false }
        let took = target.physicalInput(input, fallbackKey: nil, baseChar: nil, editingCommands: KeyCommands(), at: now)
        // With standalone modifier handling enabled, physicalInput already synthesized
        // the side-specific modifier. Preserve the older host fallback otherwise.
        return took || target.modifierKeysEnabled
    }

    func dispatchWindowPhysical(_ event: NSEvent, fallback: KeyEvent? = nil,
                                editingCommands: KeyCommands = KeyCommands()) -> Bool? {
        let raw = MacWindowEvent.rawKey(event)
        guard let physical = raw.physicalInput else {
            guard !editingCommands.cmds.isEmpty else { return nil }
            return windowInputTarget?.dispatchEditCommands(editingCommands, at: windowInputTime())
        }
        return windowInputTarget?.physicalInput(physical, fallbackKey: fallback, baseChar: raw.baseCharacter,
                                                editingCommands: editingCommands, at: windowInputTime())
    }

    func interceptWindowInput(_ event: NSEvent) -> Bool {
        if windowScript != nil {
            switch event.type {
            case .mouseEntered, .mouseMoved, .mouseExited, .leftMouseDragged, .rightMouseDragged,
                 .otherMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                 .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel, .pressure, .tabletPoint,
                 .gesture, .magnify, .smartMagnify, .rotate, .swipe, .beginGesture, .endGesture:
                return true
            default: break
            }
        }
        if terminalGpuFailure {
            // Native menus can still quit, minimize or close a failed
            // window. Do not forward other input to detached resources.
            if event.type == .keyDown, !event.isARepeat, event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "w": window?.performClose(nil)
                case "m": window?.performMiniaturize(nil)
                case "q": MacOSWindowLifecycle.requestQuit(.exit)
                default: break
                }
            }
            return true
        }
        guard windowInputTarget?.observesWindowEvents == true,
              let mapped = MacWindowEvent.map(event, in: self) else { return false }
        if event.type == .flagsChanged { observeWindowInput(.modifiersChanged(MacOSKeyMapper.mods(for: event))) }
        return interceptWindowInput(mapped, native: event)
    }

    func interceptWindowInput(_ event: WindowEvent, native: NSEvent? = nil) -> Bool {
        if terminalGpuFailure { return true }
        guard let target = windowInputTarget, target.observesWindowEvents else { return false }
        let outcome = target.runWindowEvent(event, at: windowInputTime())
        let left = if case .pointerLeft = event { true } else { false }
        if outcome.syncHost || left {
            if let native { handleWindowDrag(native) }
            if synchronizeWindowInput(shell: outcome.syncHost) { return true }
        }
        if outcome.redraw { requestRender() }
        return outcome.consumed && event.isConsumable
    }

    /// Native lifecycle callbacks run inside AppKit's own close/focus/resize
    /// dispatch. Defer shell requests to the next tick to avoid nested closes.
    func observeWindowInput(_ event: WindowEvent) {
        guard let target = windowInputTarget, target.observesWindowEvents else { return }
        let outcome = target.runWindowEvent(event, at: windowInputTime())
        if outcome.redraw || outcome.syncHost {
            DispatchQueue.main.async { [weak self] in self?.requestRender() }
        }
    }
}
#endif
