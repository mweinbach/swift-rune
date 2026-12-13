// crates/rune/src/input/window_event.rs
import RuneMotion

/// The platform's code when the switch position cannot be mapped to a W3C code.
public enum NativeKeyCode: Hashable, Sendable {
    case unidentified
    case android(UInt32)
    case macOS(UInt16)
    case windows(UInt16)
    case xkb(UInt32)
}

public enum PhysicalKey: Hashable, Sendable {
    case code(PhysicalKeyCode)
    case unidentified(NativeKeyCode)
}

public enum KeyLocation: Hashable, Sendable {
    case standard, left, right, numpad
}

public enum LogicalKey: Hashable, Sendable {
    case named(String)
    case character(String)
    case dead(Character?)
    case unidentified(NativeKeyCode)
    case web(String)
}

/// Native keyboard data, including keys that have no corresponding widget shortcut.
public struct RawKeyEvent: Equatable, Sendable {
    public var physicalKey: PhysicalKey
    public var logicalKey: LogicalKey
    public var keyWithoutModifiers: LogicalKey?
    public var location: KeyLocation
    public var pressed: Bool
    public var isRepeat: Bool
    public var text: String?
    public var mods: Mods
    public var consumedMods: Mods

    public init(
        physicalKey: PhysicalKey, logicalKey: LogicalKey, keyWithoutModifiers: LogicalKey? = nil,
        location: KeyLocation = .standard, pressed: Bool, isRepeat: Bool = false,
        text: String? = nil, mods: Mods = .none, consumedMods: Mods = .none
    ) {
        self.physicalKey = physicalKey
        self.logicalKey = logicalKey
        self.keyWithoutModifiers = keyWithoutModifiers
        self.location = location
        self.pressed = pressed
        self.isRepeat = isRepeat
        self.text = text
        self.mods = mods
        self.consumedMods = consumedMods
    }
}

/// An event observed before native window input is routed to Rune widgets.
/// Logical positions are in window points, independent of application zoom.
public enum WindowEvent: Equatable, Sendable {
    case key(RawKeyEvent)
    case ime(Ime)
    case pointerMoved(x: Float, y: Float, physicalX: Double, physicalY: Double, mods: Mods)
    case pointerEntered(mods: Mods)
    case pointerLeft(mods: Mods)
    case pointerButton(button: PointerButton, pressed: Bool, position: Vec2?, mods: Mods)
    case wheel(delta: WheelDelta, phase: GesturePhase, mods: Mods)
    case touch(id: UInt64, phase: TouchPhase, x: Float, y: Float, physicalX: Double, physicalY: Double)
    case pinchGesture(delta: Double, phase: GesturePhase, mods: Mods)
    case rotationGesture(delta: Float, phase: GesturePhase, mods: Mods)
    case doubleTapGesture(mods: Mods)
    case focused(Bool)
    case modifiersChanged(Mods)
    case resized(width: UInt32, height: UInt32)
    case moved(x: Int32, y: Int32)
    case scaleFactorChanged(scaleFactor: Double)
    case occluded(Bool)
    case closeRequested

    /// Lifecycle events are observations. The regular close request hook
    /// remains responsible for vetoing a close.
    public var isConsumable: Bool {
        switch self {
        case .key, .ime, .pointerMoved, .pointerEntered, .pointerLeft, .pointerButton,
             .wheel, .touch, .pinchGesture, .rotationGesture, .doubleTapGesture:
            true
        case .focused, .modifiersChanged, .resized, .moved, .scaleFactorChanged, .occluded, .closeRequested:
            false
        }
    }

    static func sanitizeScale(_ scale: Double) -> Double {
        scale.isFinite && scale > 0 ? scale : 1
    }

    /// Content top-left relative to the primary monitor. Subtract at double
    /// precision so two valid desktop coordinates can span the full Int32 range.
    static func screenOrigin(_ inner: (Int32, Int32), primary: (Int32, Int32) = (0, 0),
                             scale: Float) -> Vec2 {
        let divisor = sanitizeScale(Double(scale))
        return Vec2(Float((Double(inner.0) - Double(primary.0)) / divisor),
                    Float((Double(inner.1) - Double(primary.1)) / divisor))
    }
}

extension PhysicalKeyCode {
    var windowKeyLocation: KeyLocation {
        switch self {
        case .shiftLeft, .controlLeft, .altLeft, .superLeft: .left
        case .shiftRight, .controlRight, .altRight, .superRight: .right
        default: rawValue.hasPrefix("numpad") ? .numpad : .standard
        }
    }
}

extension LogicalKey {
    init(_ key: Key) {
        switch key {
        case .text(let text): self = .character(text)
        case .command(let character): self = .character(String(character))
        case .f(let number): self = .named("F\(number)")
        case .modifier(let modifier, _):
            switch modifier {
            case .shiftLeft, .shiftRight: self = .named("Shift")
            case .controlLeft, .controlRight: self = .named("Control")
            case .altLeft, .altRight: self = .named("Alt")
            case .superLeft, .superRight: self = .named("Super")
            case .metaLeft, .metaRight: self = .named("Meta")
            case .hyperLeft, .hyperRight: self = .named("Hyper")
            case .altGraph: self = .named("AltGraph")
            case .fn: self = .named("Fn")
            }
        case .media(.next): self = .named("MediaTrackNext")
        case .media(.previous): self = .named("MediaTrackPrevious")
        case .media(let media):
            self = .named("Media" + media.rawValue.prefix(1).uppercased() + media.rawValue.dropFirst())
        default:
            let name = String(describing: key)
            self = .named(name.prefix(1).uppercased() + name.dropFirst())
        }
    }
}

extension LogicalKey {
    var unmodifiedText: String? {
        switch self {
        case .character(let value): value
        case .named("Space"): " "
        default: nil
        }
    }

    var typedText: String? {
        switch self {
        case .named("Tab"): "\t"
        case .named("Enter"): "\r"
        case .named("Escape"): "\u{1B}"
        case .named("Backspace"): "\u{8}"
        default: unmodifiedText
        }
    }
}

extension RawKeyEvent {
    /// Modifiers spent producing the platform text. Control characters still carry
    /// the full chord, including Alt+Enter and Shift+Tab (window/keys.rs).
    static func consumedModifiers(windows: Bool, mods: Mods, text: String?, unmodified: String?) -> Mods {
        guard let text, !text.isEmpty, !text.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control
        }) else { return .none }
        let differs = !text.utf8.elementsEqual((unmodified ?? "").utf8)
        if windows && mods.ctrl && mods.alt {
            return Mods(shift: mods.shift && differs, ctrl: true, alt: true, cmd: mods.cmd)
        }
        return Mods(shift: mods.shift && !mods.ctrl && differs, alt: mods.alt && differs)
    }
}

extension RawKeyEvent {
    var physicalInput: PhysicalInput? {
        guard case .code(let code) = physicalKey else { return nil }
        return .key(key: code, mods: mods, pressed: pressed, repeat: isRepeat, text: text, consumedMods: consumedMods)
    }

    var baseCharacter: Character? {
        guard let value = keyWithoutModifiers?.unmodifiedText, value.unicodeScalars.count == 1 else { return nil }
        return value.first
    }

    /// Windows, Linux and web use the US switch for a non-ASCII command while keeping
    /// the layout's character as the transaction base. Two Latin layouts may disagree
    /// about a switch, so never replace an ASCII character with the US position.
    static func desktopCommand(_ character: Character, physical: PhysicalKeyCode?) -> Key {
        if !character.isASCII, let us = physical.flatMap(IOSKeys.usChar) { return .command(us) }
        if character.isASCII, let lower = character.lowercased().first { return .command(lower) }
        return .command(character)
    }

    /// A control byte such as ETX is the modifier supplement for Control-C on some hosts.
    /// Keep the key's own text when the supplement contains controls.
    static func typedText(_ supplement: String?, fallback: String?) -> String? {
        guard let supplement, !supplement.isEmpty, !supplement.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control
        }) else { return fallback }
        return supplement
    }
}
