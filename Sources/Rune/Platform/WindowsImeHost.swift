// crates/rune/src/input/host_events/ime.rs
extension LayerShellTextInput.HostImeSync {
    /// HKL packs a LANGID in its low word. Only the primary language is relevant.
    static func windowsHklIsCjk(_ layout: UInt64) -> Bool {
        switch layout & 0x03ff {
        case 0x04, 0x11, 0x12: true
        default: false
        }
    }
}

#if os(Windows)
import CRuneWin32
import Foundation

/// Publishes just the active editor's reconversion slice to the window
/// procedure. No Swift runtime borrow is needed during WM_IME_REQUEST.
@MainActor
final class WindowsImeHost {
    private var document: ImeText?
    private var activation = LayerShellTextInput.HostImeSync()

    func prewarm<State>(_ runtime: Runtime<State>, window: OpaquePointer) {
        guard runtime.windowFocused, !runtime.hasSecureFocus, !runtime.hasImeTarget else { return }
        let layout = rune_win_ime_layout(window)
        if layout.detached != 0 { activation.noteOsDetached() }
        guard !activation.isOsAssociated, layout.ime == 0,
              !LayerShellTextInput.HostImeSync.windowsHklIsCjk(layout.hkl) else { return }
        activation.parkFromDisabled()
        _ = rune_win_ime_sync(window, nil, runtime.runtimeId, 0, 1, 0, nil, 1)
    }

    func sync<State>(
        _ runtime: Runtime<State>, window: OpaquePointer, panel: OpaquePointer? = nil,
        focused: Bool, scale: Float
    ) {
        let layout = rune_win_ime_layout(window)
        if layout.detached != 0 { activation.noteOsDetached() }
        let warm = layout.ime == 0 && !LayerShellTextInput.HostImeSync.windowsHklIsCjk(layout.hkl)
        let zoom = runtime.zoom()
        let area: [Float]? = runtime.hasImeTarget ? runtime.focusedCaretRect().map {
            [$0.left * zoom, $0.top * zoom, $0.width * zoom, $0.height * zoom]
        } : nil
        let step = activation.sync(runtime, area: area, focused: focused, scale: scale, keepWarm: warm)
        let allowed = activation.isEnabled
        // Pass the current rect even when unchanged. A popup may have handed
        // ownership of this HWND back to the main window since the last sync.
        let changed = rune_win_ime_sync(window, panel, runtime.runtimeId, allowed ? 1 : 0,
                                        activation.isOsAssociated ? 1 : 0, step.cancel ? 1 : 0,
                                        allowed ? area : nil, Double(scale)) != 0
        if changed || !allowed { document = nil }
        guard allowed else { return }
        guard let next = runtime.focusedImeSnapshot(), !runtime.isAnyImeComposing else {
            if document != nil { rune_win_ime_document(window, nil, 0, 0, 0, 0) }
            document = nil
            return
        }
        if let old = document, old.startUTF8 == next.startUTF8, old.selectionUTF8 == next.selectionUTF8,
           old.text.utf8.elementsEqual(next.text.utf8) { return }
        let word = WindowsIme.reconversion(next, feed: false)
        let feed = WindowsIme.reconversion(next, feed: true)
        var units = Array(next.text.utf16)
        guard let length = UInt32(exactly: units.count) else {
            rune_win_ime_document(window, nil, 0, 0, 0, 0)
            document = nil
            return
        }
        // Distinguish an available, empty document from a disabled feed.
        if units.isEmpty { units.append(0) }
        rune_win_ime_document(window, units, length, UInt32(feed.location), UInt32(word.location), UInt32(word.length))
        document = next
    }

    static func decode(_ event: RuneWinEvent) -> ImeEvent? {
        switch event.kind {
        case RUNE_WIN_IME_ENABLED: return .enabled
        case RUNE_WIN_IME_DISABLED: return .disabled
        case RUNE_WIN_IME_PREEDIT, RUNE_WIN_IME_COMMIT:
            let units = UnsafeBufferPointer(start: event.text, count: Int(event.length))
            guard let text = String(validating: units, as: UTF16.self) else { return nil }
            if event.kind == RUNE_WIN_IME_COMMIT { return .commit(text) }
            let data = event.ime?.pointee
            let boundaries = UnsafeBufferPointer(start: data?.clauses, count: Int(data?.clause_count ?? 0))
            let attributes = UnsafeBufferPointer(start: data?.attributes, count: Int(data?.attribute_count ?? 0))
            let marked = WindowsIme.preedit(text, cursor: event.x, boundaries: Array(boundaries), attributes: Array(attributes))
            return .preedit(text, cursorUTF8: marked.cursorUTF8, clauses: marked.clauses)
        default: return nil
        }
    }

    func dispatch<State>(_ event: RuneWinEvent, to runtime: Runtime<State>, at now: Double) -> Bool {
        guard !runtime.hasSecureFocus, runtime.hasImeTarget || runtime.isAnyImeComposing,
              let ime = Self.decode(event) else { return false }
        // A confirmed range belongs only to the current snapshot. A focus
        // change or an edit between confirmation and composition invalidates it.
        var selection: Range<Int>?
        if let data = event.ime?.pointee, data.confirmed != 0, event.length > 0,
           let old = document, let current = runtime.focusedImeSnapshot(),
           old.startUTF8 == current.startUTF8, old.selectionUTF8 == current.selectionUTF8,
           old.text.utf8.elementsEqual(current.text.utf8) {
            selection = WindowsIme.confirm(old, offsetBytes: data.offset_bytes, length: data.length_units)
        }
        return runtime.dispatchImeEvent(ime, recordReleaseGuard: true, at: now,
                                        hostArrival: true, replacement: selection)
    }
}
#endif
