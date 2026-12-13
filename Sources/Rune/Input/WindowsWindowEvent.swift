#if os(Windows)
import CRuneWin32
#endif

extension ResizeEdge {
    /// Windows hit-test codes HTLEFT through HTBOTTOMRIGHT.
    var win32ResizeHit: Int32 {
        switch self {
        case .west: 10
        case .east: 11
        case .north: 12
        case .northWest: 13
        case .northEast: 14
        case .south: 15
        case .southWest: 16
        case .southEast: 17
        }
    }
}

@MainActor
enum WindowsWindowEvent {
    static func rawKey(
        vk: UInt32, scan: UInt32, layout: UInt32, shortcut: UInt32, pressed: Bool,
        isRepeat: Bool, mods: Mods, altGr: Bool
    ) -> RawKeyEvent {
        let unknown = NativeKeyCode.windows(UInt16(truncatingIfNeeded: vk))
        if vk == 0xe7 {
            return RawKeyEvent(physicalKey: .unidentified(.unidentified), logicalKey: .unidentified(unknown),
                               pressed: pressed, isRepeat: isRepeat, mods: mods)
        }
        let code = Win32Keyboard.physicalKey(scan: scan)
        let scanCode = NativeKeyCode.windows(UInt16(truncatingIfNeeded: scan))
        let physical = code.map(PhysicalKey.code) ?? .unidentified(scanCode)
        let base: LogicalKey
        switch vk {
        case 0x03 where code == .pause: base = .named("Pause")
        case 0xA0, 0xA1: base = .named("Shift")
        case 0xA2, 0xA3: base = .named("Control")
        case 0xA4, 0xA5: base = .named(altGr ? "AltGraph" : "Alt")
        case 0x5B, 0x5C: base = .named("Super")
        default:
            // MAPVK_VK_TO_CHAR marks a dead key in the high bit.
            if layout & 0x8000_0000 != 0 {
                base = .dead(Unicode.Scalar(layout & 0x7FFF_FFFF).map { Character(String($0)) })
            } else if vk != 0x20, let scalar = Unicode.Scalar(layout), scalar.properties.generalCategory != .control {
                base = .character(String(scalar).lowercased())
            } else {
                base = Win32KeyMap.translate(virtualKey: vk).map(LogicalKey.init) ?? .unidentified(unknown)
            }
        }
        var key = base
        if case .character(let value) = base {
            let produced: String
            if let scalar = Unicode.Scalar(shortcut), scalar.properties.generalCategory != .control {
                produced = String(scalar)
            } else {
                produced = mods.shift ? value.uppercased() : value
            }
            key = .character(produced)
        }
        let text: String?
        if pressed, case .named("Space") = base {
            text = RawKeyEvent.typedText(Unicode.Scalar(shortcut).map(String.init), fallback: " ")
        } else {
            text = pressed ? key.typedText : nil
        }
        let consumed = RawKeyEvent.consumedModifiers(windows: true, mods: mods, text: text,
                                                      unmodified: base.unmodifiedText)
        return RawKeyEvent(physicalKey: physical, logicalKey: key, keyWithoutModifiers: base,
                           location: code?.windowKeyLocation ?? .standard, pressed: pressed, isRepeat: isRepeat,
                           text: text, mods: mods, consumedMods: consumed)
    }

    #if os(Windows)
    static func map(_ event: RuneWinEvent, mods: Mods, scale: Float) -> WindowEvent? {
        let x = Float(event.x) / scale, y = Float(event.y) / scale
        switch event.kind {
        case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP:
            return .key(rawKey(vk: event.value, scan: event.scan, layout: event.layout_char, shortcut: event.shortcut_char,
                               pressed: event.kind == RUNE_WIN_KEY_DOWN, isRepeat: event.repeated != 0,
                               mods: mods, altGr: mods.ctrl && event.mods & 16 != 0))
        case RUNE_WIN_IME_PREEDIT, RUNE_WIN_IME_COMMIT, RUNE_WIN_IME_ENABLED, RUNE_WIN_IME_DISABLED:
            return WindowsImeHost.decode(event).map { .ime($0.shellEvent) }
        case RUNE_WIN_MOVE, RUNE_WIN_PEN_HOVER:
            return .pointerMoved(x: x, y: y, physicalX: Double(event.x), physicalY: Double(event.y), mods: mods)
        case RUNE_WIN_LEAVE: return .pointerLeft(mods: mods)
        case RUNE_WIN_DOWN, RUNE_WIN_UP:
            let buttons: [PointerButton] = [.primary, .secondary, .middle, .back, .forward]
            guard Int(event.value) < buttons.count else { return nil }
            return .pointerButton(button: buttons[Int(event.value)], pressed: event.kind == RUNE_WIN_DOWN,
                                  position: Vec2(x, y), mods: mods)
        case RUNE_WIN_WHEEL:
            let delta: WheelDelta = event.horizontal != 0
                ? .lines(dx: event.ticks, dy: 0) : .lines(dx: 0, dy: event.ticks)
            return .wheel(delta: delta, phase: .changed, mods: mods)
        case RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_MOVE, RUNE_WIN_TOUCH_UP, RUNE_WIN_TOUCH_CANCEL:
            let phase: TouchPhase = switch event.kind {
            case RUNE_WIN_TOUCH_DOWN: .started
            case RUNE_WIN_TOUCH_MOVE: .moved
            case RUNE_WIN_TOUCH_UP: .ended
            default: .cancelled
            }
            return .touch(id: UInt64(event.value), phase: phase, x: x, y: y,
                          physicalX: Double(event.x), physicalY: Double(event.y))
        case RUNE_WIN_FOCUS: return .focused(event.value != 0)
        case RUNE_WIN_POSITION: return .moved(x: event.x, y: event.y)
        case RUNE_WIN_SIZE: return .resized(width: UInt32(clamping: event.x), height: UInt32(clamping: event.y))
        case RUNE_WIN_VISIBILITY: return .occluded(event.value == 0)
        case RUNE_WIN_CLOSE where event.value != 0: return .closeRequested
        default: return nil
        }
    }
    #endif
}
