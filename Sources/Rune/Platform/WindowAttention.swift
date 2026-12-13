// crates/rune/src/window/handle.rs, platform/macos/attention.rs and platform/win32/taskbar.rs
#if os(macOS)
import AppKit
#endif

/// Requests attention without activating, raising or restoring a desktop window.
/// The desktop may suppress the alert while notifications are silenced.
public enum Attention: Hashable, Sendable {
    /// A short, non-repeating alert.
    case informational
    /// Repeats until the app becomes active or the request is cancelled, where supported.
    case critical
}

/// The wrapper distinguishes cancellation from an absent shell request.
public struct WindowAttentionRequest: Equatable, Sendable {
    public let attention: Attention?

    public init(_ attention: Attention?) { self.attention = attention }

    /// FlashWindowEx takes FLASHW_TRAY and optionally FLASHW_TIMERNOFG.
    var windows: (flags: UInt32, count: UInt32) {
        switch attention {
        case .informational: (0x2, 2)
        case .critical: (0x2 | 0xc, 0)
        case nil: (0, 0)
        }
    }
}

extension Tx {
    /// Ask this window to signal attention. Pass nil to cancel any active request.
    public mutating func requestAttention(_ attention: Attention?) {
        #if !os(WASI)
        runtimeActions["windowAttention"] = WindowAttentionRequest(attention)
        #endif
    }
}

extension Runtime {
    /// Returns the latest request exactly once. A request with nil attention is a cancellation.
    public func takeWindowAttentionRequest() -> WindowAttentionRequest? {
        defer { windowEffects.pendingAttention = nil }
        return windowEffects.pendingAttention
    }
}

/// AppKit requests are process-wide, but each window must cancel only its own identifier.
@MainActor
final class WindowUserAttention {
    private(set) var active: Int?
    nonisolated init() {}

    func apply(_ attention: Attention?, request: (Attention) -> Int, cancel: (Int) -> Void) {
        if let previous = active {
            active = nil
            cancel(previous)
        }
        if let attention {
            let identifier = request(attention)
            if identifier != 0 { active = identifier }
        }
    }

    #if os(macOS)
    func apply(_ attention: Attention?, to window: NSWindow?) {
        guard attention == nil || window?.isVisible == true || window?.isMiniaturized == true else { return }
        apply(attention, request: { kind in
            NSApplication.shared.requestUserAttention(kind == .critical ? .criticalRequest : .informationalRequest)
        }, cancel: { identifier in
            NSApplication.shared.cancelUserAttentionRequest(identifier)
        })
    }
    #endif
}
