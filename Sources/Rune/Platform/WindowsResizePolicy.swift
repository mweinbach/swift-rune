import Foundation

extension ResizeSync {
    // Keep the automatic choice conservative until verified on a live
    // Windows desktop. Explicit environment settings override each builder.
    internal func resolved(environment: String?) -> Self {
        switch environment?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on": .on
        case "0", "false", "no", "off": .off
        case "auto": .auto
        default: self
        }
    }

    internal var enabled: Bool { self == .on }

    internal var effective: Self {
        resolved(environment: ProcessInfo.processInfo.environment["RUNE_RESIZE_SYNC"])
    }
}

extension Win32ResizeSync {
    internal enum PrimingAction: Equatable { case detachWithoutRender, abortUnavailable, renderAndPoll }

    internal static func primingAction(
        needsFrame: Bool, presentedAt: UInt64, dwmFrame: UInt64?
    ) -> PrimingAction {
        guard !needsFrame else { return .renderAndPoll }
        guard let frame = dwmFrame else { return .abortUnavailable }
        return frame >= presentedAt && frame - presentedAt >= detachDwmFrames
            ? .detachWithoutRender : .renderAndPoll
    }

    // A titlebar move may never resize. Only a sizing command with known,
    // matching dimensions can pay for the initial frame ahead of WM_SIZE.
    internal static func preprimeTarget(
        allowed: Bool, sizing: Bool, exited: Bool, inSizeMove: Bool, drawable: Bool,
        configured: (UInt32, UInt32), client: (UInt32, UInt32)
    ) -> (UInt32, UInt32)? {
        guard allowed, sizing, !exited, inSizeMove, drawable, configured.0 > 0, configured.1 > 0,
              configured == client else { return nil }
        return configured
    }
}
