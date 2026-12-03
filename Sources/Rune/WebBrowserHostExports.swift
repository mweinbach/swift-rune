import Foundation

// WASI exports for the web host features added in the 1f3a96306..dc55e616e sync
// (`App.devState` 2f975a394, canvas drop routing bf28c3b5a, keep-awake 38695c064).

#if os(WASI)
extension RuneWebReactor {
    /// Copies `data` into the shared exchange buffer and returns its length (0 when it can't).
    static func publish(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        guard let bytes = reserve(data.count) else { return 0 }
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        return data.count
    }

    /// Reads `length` UTF-8 bytes the page wrote into the exchange buffer.
    static func readString(_ length: Int) -> String? {
        guard length >= 0, length <= capacity else { return nil }
        guard length > 0 else { return "" }
        guard let bytes = buffer else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: bytes, count: length), as: UTF8.self)
    }
}

/// Reads the page's `location.pathname` (UTF-8, `length` bytes in the exchange buffer) and
/// returns the length of this app's dev-state `sessionStorage` key, or 0 when the app set no
/// `App.devState` (`platform/web/dev_state.rs`).
@MainActor @_cdecl("rune_web_dev_state_key")
func runeWebDevStateKey(_ length: Int) -> Int {
    guard let session = RuneWebReactor.session, let pathname = RuneWebReactor.readString(length),
          let key = session.devStateKey(pathname) else { return 0 }
    return RuneWebReactor.publish(Data(key.utf8))
}

/// Restores a stored snapshot (`length` bytes of base64 in the exchange buffer) right after
/// startup. Returns 1 when the app's `restore` ran; a corrupt or oversized payload is ignored.
@MainActor @_cdecl("rune_web_dev_state_restore")
func runeWebDevStateRestore(_ length: Int) -> Int32 {
    guard let session = RuneWebReactor.session, let encoded = RuneWebReactor.readString(length) else { return 0 }
    guard session.restoreDevState(encoded) else { return 0 }
    session.requestPaint()
    return 1
}

/// Saves the state for a reload: the encoded length in the exchange buffer, or -1 when the
/// snapshot exceeds the cap and the page should clear any stale entry.
@MainActor @_cdecl("rune_web_dev_state_save")
func runeWebDevStateSave() -> Int {
    guard let encoded = RuneWebReactor.session?.saveDevState() else { return -1 }
    if encoded.isEmpty { return 0 }
    let data = Data(encoded.utf8)
    let written = RuneWebReactor.publish(data)
    return written == data.count ? written : -1
}

/// The drop effect/claim word for the page right after a `file_drag_over` / `file_drop` event:
/// bits 0-1 effect (0 none, 1 copy, 2 move, 3 link), bit 3 claimed (`sync_drop`,
/// `sync_drop_claimed`).
@MainActor @_cdecl("rune_web_drop_state")
func runeWebDropState() -> Int32 { RuneWebReactor.session?.dropState() ?? 0 }

/// The page's Screen Wake Lock command for `App.keepAwake` / `Tx.setKeepAwake`: 1 acquire,
/// 0 release, -1 unchanged (`input::sync_keep_awake`).
@MainActor @_cdecl("rune_web_keep_awake")
func runeWebKeepAwake() -> Int32 { RuneWebReactor.session?.takeKeepAwake() ?? -1 }

/// Drains queued print jobs as a JSON array for the page's hidden-iframe print bridge.
@MainActor @_cdecl("rune_web_print")
func runeWebPrint() -> Int {
    guard let data = RuneWebReactor.session?.takePrintJobs() else { return 0 }
    return RuneWebReactor.publish(data)
}
#endif
