import Foundation

// MARK: - Hardware Media Keys (`crates/rune/src/input/media_keys.rs`)

/// Decoded hardware media transport key transition (`media_keys::DecodedMediaKey`).
public struct DecodedMediaKey: Sendable, Equatable {
    public var key: MediaKey
    public var pressed: Bool
    public var isRepeat: Bool

    public init(key: MediaKey, pressed: Bool, isRepeat: Bool = false) {
        self.key = key
        self.pressed = pressed
        self.isRepeat = isRepeat
    }
}

public extension MediaKey {
    /// Parses upstream chord / script names for media transport keys.
    static func parse(_ name: String) -> MediaKey? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mediaplaypause", "playpause": return .playPause
        case "mediaplay", "play": return .play
        case "mediapause", "pause": return .pause
        case "mediatracknext", "medianext", "next": return .next
        case "mediatrackprevious", "mediaprevious", "mediaprev", "prev", "previous": return .previous
        case "mediastop", "stop": return .stop
        case "mediafastforward", "fastforward": return .fastForward
        case "mediarewind", "rewind": return .rewind
        default: return nil
        }
    }

    /// Canonical lowercase chord token matching upstream `key_table.rs`.
    var canonicalName: String {
        switch self {
        case .playPause: return "mediaplaypause"
        case .play: return "mediaplay"
        case .pause: return "mediapause"
        case .next: return "mediatracknext"
        case .previous: return "mediatrackprevious"
        case .stop: return "mediastop"
        case .fastForward: return "mediafastforward"
        case .rewind: return "mediarewind"
        }
    }

    /// Canonical media transport key label for Windows and Linux chords.
    var transportLabel: String {
        switch self {
        case .playPause: return "Play/Pause"
        case .play: return "Play"
        case .pause: return "Pause"
        case .next: return "Next Track"
        case .previous: return "Previous Track"
        case .stop: return "Stop"
        case .fastForward: return "Fast Forward"
        case .rewind: return "Rewind"
        }
    }

    /// Human-readable keycap glyph for screencast overlays and menus.
    var keycapLabel: String {
        switch self {
        case .playPause: return "⏯"
        case .play: return "▶"
        case .pause: return "⏸"
        case .next: return "⏭"
        case .previous: return "⏮"
        case .stop: return "⏹"
        case .fastForward: return "⏩"
        case .rewind: return "⏪"
        }
    }

    /// Decodes a macOS `NSEventTypeSystemDefined` (`subtype == 8`) `data1` word into a media key transition
    /// (`crates/rune/src/input/media_keys.rs::decode_system_defined`).
    static func decodeMacOSSystemDefined(subtype: Int16, data1: Int) -> DecodedMediaKey? {
        // NX_SUBTYPE_AUX_CONTROL_BUTTONS = 8
        guard subtype == 8 else { return nil }
        let keyCode = (data1 >> 16) & 0xFFFF
        let flags = data1 & 0x0000_FFFF
        let keyState = (flags & 0xFF00) >> 8
        // 0x0A = key down, 0x0B = key up
        let pressed: Bool
        switch keyState {
        case 0x0A: pressed = true
        case 0x0B: pressed = false
        default: return nil
        }
        let isRepeat = pressed && (flags & 0x01) != 0
        // NX_KEYTYPE_PLAY=16, NEXT=17, PREVIOUS=18, FAST=19, REWIND=20
        let mediaKey: MediaKey
        switch keyCode {
        case 16: mediaKey = .playPause
        case 17: mediaKey = .next
        case 18: mediaKey = .previous
        case 19: mediaKey = .fastForward
        case 20: mediaKey = .rewind
        default: return nil
        }
        return DecodedMediaKey(key: mediaKey, pressed: pressed, isRepeat: isRepeat)
    }

    /// Decodes macOS `NSEventModifierFlags` bits into `Mods` (`media_keys::mods_from_macos_flags`).
    static func modsFromMacOSFlags(_ flags: UInt) -> Mods {
        let shiftBit: UInt = 1 << 17
        let ctrlBit: UInt = 1 << 18
        let altBit: UInt = 1 << 19
        let cmdBit: UInt = 1 << 20
        let logo = (flags & cmdBit) != 0
        return Mods(
            shift: (flags & shiftBit) != 0,
            ctrl: (flags & ctrlBit) != 0,
            alt: (flags & altBit) != 0,
            cmd: logo,
            logo: logo
        )
    }
}
