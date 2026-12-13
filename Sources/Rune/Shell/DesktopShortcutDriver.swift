#if (os(Linux) || os(Windows)) && canImport(CRuneDesktopServices)
import CRuneDesktopServices

private final class DesktopShortcutReceiver: Sendable {
    let sink: ShortcutSink
    let doubleTaps: ShortcutDoubleTapDispatcher
    let windows: Bool
    init(sink: @escaping ShortcutSink, windows: Bool) {
        self.sink = sink
        self.doubleTaps = ShortcutDoubleTapDispatcher(sink: sink)
        self.windows = windows
    }
}

/// `RuneHotkeyPhaseSink`: `phase` is `RUNE_HOTKEY_PRESSED` / `RUNE_HOTKEY_RELEASED` (b95c7652a).
private func receiveDesktopShortcut(_ context: UnsafeMutableRawPointer?, _ id: UInt32, _ phase: UInt8,
                                    _ token: UnsafePointer<CChar>?) {
    guard let context else { return }
    let receiver = Unmanaged<DesktopShortcutReceiver>.fromOpaque(context).takeUnretainedValue()
    let shortcutPhase: ShortcutPhase = Int(phase) == Int(RUNE_HOTKEY_RELEASED) ? .released : .pressed
    receiver.sink(id, shortcutPhase, token.map { String(cString: $0) })
}

/// `RuneHotkeyModifierSink`: every raw key-down/up while a double-press is registered. `key` is a
/// Win32 VK on Windows and an X11 keysym on Linux; `timeMs` is the OS's wrapping millisecond clock.
private func receiveDesktopModifierKey(_ context: UnsafeMutableRawPointer?, _ key: UInt32, _ down: UInt8,
                                       _ timeMs: UInt32) {
    guard let context else { return }
    let receiver = Unmanaged<DesktopShortcutReceiver>.fromOpaque(context).takeUnretainedValue()
    if receiver.windows {
        receiver.doubleTaps.handleWin32Key(vk: key, down: down != 0, rawTimeMs: timeMs)
    } else {
        receiver.doubleTaps.handleX11Key(modifier: GlobalShortcutKeyDecoding.x11KeysymToModifier(key), down: down != 0, rawTimeMs: timeMs)
    }
}

/// Runs on the shortcut service's owner thread. Native listeners deliver through
/// the shared sink, which enqueues state changes on the owning window's turn.
final class DesktopShortcutDriver: ShortcutPhaseBackendDriver, ShortcutBatchBackendDriver {
    private let manager: UnsafeMutableRawPointer
    private let receiver: DesktopShortcutReceiver
    #if os(Linux)
    private let portal: WaylandShortcutBindings?
    #endif
    private let bind: (UnsafeMutableRawPointer?, UInt32, UInt8, UnsafePointer<CChar>?, UInt8) -> Int32
    private let unbind: (UnsafeMutableRawPointer?, UInt32) -> Int32
    private let setModifierSink: (UnsafeMutableRawPointer?, RuneHotkeyModifierSink?, UnsafeMutableRawPointer?) -> Int32
    private let close: (UnsafeMutableRawPointer?) -> Void
    private var modifierSinkInstalled = false

    init(wayland: Bool, sink: @escaping ShortcutSink) throws(ShortcutError) {
        let open: (RuneHotkeyPhaseSink?, UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer?
        #if os(Windows)
        open = rune_win_hotkeys_open_phased
        bind = rune_win_hotkeys_register_ex
        unbind = rune_win_hotkeys_unregister
        setModifierSink = rune_win_hotkeys_set_modifier_sink
        close = rune_win_hotkeys_close
        let windows = true
        #else
        if wayland {
            open = rune_portal_hotkeys_open_phased
            bind = rune_portal_hotkeys_register_ex
            unbind = rune_portal_hotkeys_unregister
            setModifierSink = rune_portal_hotkeys_set_modifier_sink
            close = rune_portal_hotkeys_close
        } else {
            open = rune_x11_hotkeys_open_phased
            bind = rune_x11_hotkeys_register_ex
            unbind = rune_x11_hotkeys_unregister
            setModifierSink = rune_x11_hotkeys_set_modifier_sink
            close = rune_x11_hotkeys_close
        }
        let windows = false
        #endif
        let receiver = DesktopShortcutReceiver(sink: sink, windows: windows)
        self.receiver = receiver
        var status = Int32(RUNE_HOTKEY_FAILED)
        #if os(Linux)
        let portal = wayland ? WaylandShortcutBindings(sink: sink) : nil
        self.portal = portal
        if let portal {
            guard let manager = rune_portal_hotkeys_open_set(receivePortalShortcut,
                Unmanaged.passUnretained(portal).toOpaque(), RuneAppIdentity.appId, &status) else {
                throw Self.error(status, id: 0, accelerator: "")
            }
            self.manager = manager
            return
        }
        #endif
        guard let manager = open(receiveDesktopShortcut, Unmanaged.passUnretained(receiver).toOpaque(), &status) else {
            throw Self.error(status, id: 0, accelerator: "")
        }
        self.manager = manager
    }

    deinit {
        // close joins the listener before its borrowed Swift context can go away.
        #if os(Linux)
        if let portal {
            portal.close(manager)
            withExtendedLifetime(portal) { close(manager) }
            return
        }
        #endif
        withExtendedLifetime(receiver) { close(manager) }
    }

    func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError> {
        register(id: id, shortcut: shortcut, details: .default)
    }

    func register(id: UInt32, shortcut: ParsedShortcut, details: ShortcutDetails) -> Result<Void, ShortcutError> {
        #if os(Linux)
        if let portal {
            return portal.register(manager, [.init(id: id, shortcut: shortcut, details: details)]).first
                ?? .failure(.notRunning)
        }
        #endif
        let wantsRelease: UInt8 = details.wantsRelease ? 1 : 0
        let status = shortcut.keyName.withCString { bind(manager, id, shortcut.mods & 0x0f, $0, wantsRelease) }
        return status == RUNE_HOTKEY_OK ? .success(()) : .failure(Self.error(status, id: id, accelerator: shortcut.description))
    }

    func registerBatch(_ items: [ShortcutRegistration]) -> [Result<Void, ShortcutError>] {
        #if os(Linux)
        if let portal { return portal.register(manager, items) }
        #endif
        return items.map { register(id: $0.id, shortcut: $0.shortcut, details: $0.details) }
    }

    func registerDoublePress(id: UInt32, trigger: DoublePress, wantsRelease: Bool) -> Result<Void, ShortcutError> {
        _ = wantsRelease
        if case .failure(let error) = receiver.doubleTaps.register(id, trigger) {
            return .failure(error)
        }
        if !modifierSinkInstalled {
            let status = setModifierSink(manager, receiveDesktopModifierKey, Unmanaged.passUnretained(receiver).toOpaque())
            guard status == RUNE_HOTKEY_OK else {
                _ = receiver.doubleTaps.unregister(id)
                return .failure(Self.error(status, id: id, accelerator: trigger.description))
            }
            modifierSinkInstalled = true
        }
        return .success(())
    }

    func unregister(id: UInt32) -> Result<Void, ShortcutError> {
        #if os(Linux)
        if let portal { return portal.unregister(manager, id: id) }
        #endif
        if receiver.doubleTaps.contains(id) {
            let result = receiver.doubleTaps.unregister(id)
            if receiver.doubleTaps.isEmpty && modifierSinkInstalled {
                _ = setModifierSink(manager, nil, nil)
                modifierSinkInstalled = false
            }
            return result
        }
        let status = unbind(manager, id)
        return status == RUNE_HOTKEY_OK ? .success(()) : .failure(Self.error(status, id: id, accelerator: ""))
    }

    static func error(_ status: Int32, id: UInt32, accelerator: String) -> ShortcutError {
        switch Int(status) {
        case RUNE_HOTKEY_CONFLICT: .alreadyInUse(owner: nil)
        case RUNE_HOTKEY_INVALID: .invalidAccelerator(accelerator)
        case RUNE_HOTKEY_UNKNOWN_ID: .unknownId(String(id))
        case RUNE_HOTKEY_UNSUPPORTED: .unsupported
        case RUNE_HOTKEY_DENIED: .permissionDenied
        default: .rejectedByOS("The desktop shortcut service could not complete its request.")
        }
    }

    static var usesWayland: Bool {
        #if os(Linux)
        rune_hotkeys_uses_wayland() != 0
        #else
        false
        #endif
    }
}
#endif
