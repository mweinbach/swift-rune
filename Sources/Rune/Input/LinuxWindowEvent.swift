#if os(Linux)
import CRuneLinux

extension ResizeEdge {
    /// EWMH _NET_WM_MOVERESIZE, in clockwise order.
    var linuxMoveResizeDirection: Int32 {
        switch self {
        case .northWest: 0
        case .north: 1
        case .northEast: 2
        case .east: 3
        case .southEast: 4
        case .south: 5
        case .southWest: 6
        case .west: 7
        }
    }
}

enum LinuxWindowEvent {
    static func rawKey(_ event: RuneLinuxEvent, mods: Mods) -> RawKeyEvent {
        let code = LinuxDesktopKey.physical(event.scan)
        let physical: PhysicalKey = code.map(PhysicalKey.code) ?? .unidentified(.unidentified)
        let base: LogicalKey
        if let key = LinuxDesktopKey.logical(event.code, mods: .none) {
            base = LogicalKey(key)
        } else {
            switch code {
            case .altLeft, .altRight:
                base = .named(event.modifiers & UInt32(RuneLinuxAltGr) != 0 ? "AltGraph" : "Alt")
            case .shiftLeft, .shiftRight: base = .named("Shift")
            case .controlLeft, .controlRight: base = .named("Control")
            case .superLeft, .superRight: base = .named("Super")
            default: base = .unidentified(.unidentified)
            }
        }
        var logical = base
        if case .character(let value) = base {
            // SDL2 reports unshifted key symbols. Composition follows in the text input event.
            let caps = event.modifiers & UInt32(RuneLinuxCapsLock) != 0
            logical = .character(mods.shift != caps ? value.uppercased() : value)
        }
        let text = event.active ? logical.typedText : nil
        let consumed = RawKeyEvent.consumedModifiers(windows: false, mods: mods, text: text,
                                                      unmodified: base.unmodifiedText)
        return RawKeyEvent(physicalKey: physical, logicalKey: logical, keyWithoutModifiers: base,
                           location: code?.windowKeyLocation ?? .standard, pressed: event.active,
                           isRepeat: event.repeated, text: text, mods: mods, consumedMods: consumed)
    }

    static func button(_ number: Int32) -> PointerButton? {
        switch number {
        case 1: .primary
        case 2: .middle
        case 3: .secondary
        case 4: .back
        case 5: .forward
        default: number > 0 ? UInt16(exactly: number).map(PointerButton.other) : nil
        }
    }

    static func map(_ event: RuneLinuxEvent, mods: Mods, scale: Double) -> WindowEvent? {
        let s = WindowEvent.sanitizeScale(scale)
        switch event.kind {
        case RuneLinuxKey: return .key(rawKey(event, mods: mods))
        case RuneLinuxText:
            guard let text = event.text else { return nil }
            return .ime(.commit(String(cString: text)))
        case RuneLinuxPreedit:
            guard let raw = event.text else { return nil }
            let text = String(cString: raw)
            let cursor = LinuxDesktopKey.preeditSelection(in: text, start: event.start, length: event.length)
            return .ime(.preedit(ImePreedit(text: text, cursorUTF8: cursor)))
        case RuneLinuxEnter: return .pointerEntered(mods: mods)
        case RuneLinuxLeave: return .pointerLeft(mods: mods)
        case RuneLinuxMotion:
            return .pointerMoved(x: event.x, y: event.y, physicalX: Double(event.x) * s,
                                 physicalY: Double(event.y) * s, mods: mods)
        case RuneLinuxButton:
            guard let button = button(event.code) else { return nil }
            return .pointerButton(button: button, pressed: event.active, position: Vec2(event.x, event.y), mods: mods)
        case RuneLinuxTouchDown, RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel:
            let phase: TouchPhase = switch event.kind {
            case RuneLinuxTouchDown: .started
            case RuneLinuxTouchMove: .moved
            case RuneLinuxTouchUp: .ended
            default: .cancelled
            }
            return .touch(id: UInt64(bitPattern: event.fingerID), phase: phase,
                          x: event.x, y: event.y, physicalX: Double(event.x) * s, physicalY: Double(event.y) * s)
        case RuneLinuxFocus: return .focused(event.active)
        case RuneLinuxVisibility: return .occluded(!event.active)
        case RuneLinuxMoved: return .moved(x: Int32(clamping: Int64(event.x)), y: Int32(clamping: Int64(event.y)))
        case RuneLinuxClose: return .closeRequested
        default: return nil
        }
    }
}
#endif
