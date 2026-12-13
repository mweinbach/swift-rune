import Foundation
import RuneRef
#if os(WASI) && RUNE_BROWSER_TEXT && DEBUG
import CRuneDesktopText
#endif

/// The web half of `App.devState` (upstream `2f975a394`, `app/dev_state.rs` +
/// `platform/web/dev_state.rs`): an app-scoped `sessionStorage` key and a bounded,
/// strictly-validated base64 payload that carries developer-chosen state across a dev reload.
///
/// Debug reactors take a stored snapshot while constructing the host, before
/// app setup. Older reactors restore through `rune_web_dev_state_restore`.
/// `rune-web-dev-state.mjs` registers `window.__runeDevSave` plus a `pagehide`
/// listener that saves the current state (`rune_web_dev_state_save`). Storage, quota and decode
/// failures are ignored: a missing, corrupt or oversized snapshot never reaches the app.
public enum WebDevState {
    /// Prefix of every stored key (`STORAGE_KEY_PREFIX`).
    public static let storageKeyPrefix = "rune.dev_state.v1:"
    /// Largest stored base64 string (`MAX_ENCODED_BYTES`, 4 MiB).
    public static let maxEncodedBytes = 4 * 1024 * 1024
    /// Largest raw snapshot that fits the base64 cap (`MAX_RAW_BYTES`, 3 MiB).
    public static let maxRawBytes = (maxEncodedBytes / 4) * 3

    /// A deterministic, bounded, app-scoped key from the page path, app title and optional
    /// mounted canvas id (`storage_key`): BLAKE3 over length-prefixed fields, first 32 hex digits.
    public static func storageKey(title: String, canvasId: String?, pathname: String) -> String {
        var input: [UInt8] = Array("rune.dev_state.v1\u{0}".utf8)
        appendLengthPrefixed(&input, Array(pathname.utf8))
        appendLengthPrefixed(&input, Array(title.utf8))
        if let canvasId {
            input.append(1)
            appendLengthPrefixed(&input, Array(canvasId.utf8))
        } else {
            input.append(0)
        }
        let hex = Blake3.hashHex(input)
        return storageKeyPrefix + String(hex.prefix(32))
    }

    #if os(WASI) && RUNE_BROWSER_TEXT && DEBUG
    static func takeStartupPayload(title: String, canvasId: String?) -> String? {
        func read(_ length: Int32) -> String? {
            guard length >= 0, length <= maxEncodedBytes else { return nil }
            var bytes = [UInt8](repeating: 0, count: Int(length))
            let ok = bytes.withUnsafeMutableBufferPointer {
                rune_browser_dev_state_read($0.baseAddress, $0.count)
            }
            return ok != 0 ? String(validating: bytes, as: UTF8.self) : nil
        }
        guard let path = read(rune_browser_dev_state_length(nil, 0)) else { return nil }
        let key = storageKey(title: title, canvasId: canvasId, pathname: path)
        return read(rune_browser_dev_state_length(key, key.utf8.count))
    }
    #endif

    private static func appendLengthPrefixed(_ out: inout [UInt8], _ bytes: [UInt8]) {
        var len = UInt64(bytes.count).littleEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(contentsOf: bytes)
    }

    private static let table = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    /// Standard RFC 4648 base64 when `bytes` fits `maxRawBytes`, else `nil` (`encode_payload`).
    public static func encodePayload(_ bytes: [UInt8]) -> String? {
        guard bytes.count <= maxRawBytes else { return nil }
        if bytes.isEmpty { return "" }
        var out: [UInt8] = []
        out.reserveCapacity((bytes.count + 2) / 3 * 4)
        var i = 0
        while i < bytes.count {
            let n = min(3, bytes.count - i)
            let b0 = bytes[i]
            let b1: UInt8 = n > 1 ? bytes[i + 1] : 0
            let b2: UInt8 = n > 2 ? bytes[i + 2] : 0
            out.append(table[Int(b0 >> 2)])
            out.append(table[Int(((b0 & 0x03) << 4) | (b1 >> 4))])
            out.append(n > 1 ? table[Int(((b1 & 0x0f) << 2) | (b2 >> 6))] : UInt8(ascii: "="))
            out.append(n > 2 ? table[Int(b2 & 0x3f)] : UInt8(ascii: "="))
            i += 3
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Decodes a payload stored by `encodePayload` (`decode_payload`): rejects oversized strings,
    /// lengths that aren't a multiple of 4, invalid characters, misplaced padding and non-zero
    /// trailing bits.
    public static func decodePayload(_ encoded: String) -> [UInt8]? {
        let input = Array(encoded.utf8)
        guard input.count <= maxEncodedBytes, input.count % 4 == 0 else { return nil }
        if input.isEmpty { return [] }
        var out: [UInt8] = []
        out.reserveCapacity(input.count / 4 * 3)
        let chunks = input.count / 4
        let pad = UInt8(ascii: "=")
        for idx in 0..<chunks {
            let base = idx * 4
            guard let a = digit(input[base]), let b = digit(input[base + 1]) else { return nil }
            let padC = input[base + 2] == pad
            let padD = input[base + 3] == pad
            if (padC || padD) && idx != chunks - 1 { return nil }
            if padC && !padD { return nil }
            out.append((a << 2) | (b >> 4))
            if padC {
                guard b & 0x0f == 0 else { return nil }
                continue
            }
            guard let c = digit(input[base + 2]) else { return nil }
            out.append((b << 4) | (c >> 2))
            if padD {
                guard c & 0x03 == 0 else { return nil }
                continue
            }
            guard let d = digit(input[base + 3]) else { return nil }
            out.append((c << 6) | d)
        }
        return out
    }

    private static func digit(_ b: UInt8) -> UInt8? {
        switch b {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): return b - UInt8(ascii: "A")
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return b - UInt8(ascii: "a") + 26
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return b - UInt8(ascii: "0") + 52
        case UInt8(ascii: "+"): return 62
        case UInt8(ascii: "/"): return 63
        default: return nil
        }
    }
}

/// The save and restore callbacks `App.devState` registers (`DevState<S>`): `save` snapshots
/// the state before a reload; `restore` receives the owned bytes once, right after startup.
/// Shared with the desktop dev-restart handoff (`Platform/DevStateHandoff.swift`).
public typealias WebDevStateHooks<State> = DevStateHooks<State>

/// The primary canvas and its siblings share one model. A synchronous reload
/// callback can run inside an update, enter/leave hook or another snapshot.
/// Mirror SharedWebApp::save_dev_state's try_borrow_mut across all canvases.
final class WebModelAccess {
    var depth = 0
}

extension WebAppHost {
    /// The `sessionStorage` key for this app on `pathname`, or `nil` when no dev state is
    /// configured (the page then installs no save hook).
    public func devStateKey(pathname: String) -> String? {
        guard devState != nil else { return nil }
        return WebDevState.storageKey(title: devStateTitle, canvasId: config.canvasId, pathname: pathname)
    }

    /// Restores a stored snapshot into the state and schedules a commit. A corrupt or oversized
    /// payload is ignored. Returns whether `restore` ran.
    @discardableResult
    public func restoreDevState(encoded: String) -> Bool {
        guard let devState, runtime.webModelAccess?.depth == 0,
              let bytes = WebDevState.decodePayload(encoded) else { return false }
        devState.restore(&runtime.turnState, bytes)
        runtime.markNeedsCommit()
        return true
    }

    /// The encoded snapshot to store, or `nil` when it exceeds the size cap and any stale entry
    /// should be cleared (`store_bytes`). Also `nil` without dev state or while
    /// a canvas is using the model.
    public func saveDevState() -> String? {
        guard let devState, runtime.webModelAccess?.depth == 0 else { return nil }
        return WebDevState.encodePayload(runtime.withTurnRead(devState.save))
    }
}
