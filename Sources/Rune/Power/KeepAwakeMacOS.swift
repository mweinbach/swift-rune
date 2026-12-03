import Foundation
#if os(macOS) && canImport(IOKit)
import IOKit.pwr_mgt

// =============================================================================
// macOS keep-awake backend (`platform/idle_inhibit/macos.rs`, commit `38695c064`)
// =============================================================================

/// macOS idle-inhibit backend using IOKit's `IOPMAssertionCreateWithName` /
/// `IOPMAssertionRelease` (`idle_inhibit/macos.rs`).
///
/// Each shown window holding keep-awake owns its own `IOPMAssertionID` with type
/// `kIOPMAssertionTypePreventUserIdleDisplaySleep`; `powerd` refcounts assertions across windows
/// and releases them automatically if the process exits.
public struct MacKeepAwakeBackend: KeepAwakeBackend {
    public init() {}

    public func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError> {
        MacKeepAwakeHold.acquire(reason: request.reason).map { $0 as any KeepAwakeHold }
    }
}

/// RAII wrapper around one macOS IOKit display-sleep assertion (`MacGuard`).
public final class MacKeepAwakeHold: KeepAwakeHold {
    /// `kIOPMAssertionTypePreventUserIdleDisplaySleep`.
    public static let assertionType = "PreventUserIdleDisplaySleep"

    public private(set) var assertionID: IOPMAssertionID?

    private init(id: IOPMAssertionID) { self.assertionID = id }

    /// Creates a `PreventUserIdleDisplaySleep` assertion named `reason` (default
    /// ``KeepAwake/defaultAssertionName``).
    public static func acquire(reason: String) -> Result<MacKeepAwakeHold, KeepAwakeError> {
        let name = reason.isEmpty ? KeepAwake.defaultAssertionName : reason
        var id: IOPMAssertionID = 0
        let kr = IOPMAssertionCreateWithName(
            assertionType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &id
        )
        guard kr == kIOReturnSuccess else {
            return .failure(KeepAwakeError("IOPMAssertionCreateWithName failed (IOReturn \(kr))"))
        }
        return .success(MacKeepAwakeHold(id: id))
    }

    public func release() {
        guard let id = assertionID else { return }
        assertionID = nil
        _ = IOPMAssertionRelease(id)
    }

    deinit { release() }
}
#endif
