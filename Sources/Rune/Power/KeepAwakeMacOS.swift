import Foundation

extension KeepAwakeScope {
    var assertionType: String {
        self == .system ? "PreventUserIdleSystemSleep" : "PreventUserIdleDisplaySleep"
    }

    func assertionName(_ reason: String) -> String {
        let name = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return self == .system ? "Rune keep system awake" : KeepAwake.defaultAssertionName
    }
}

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
    public static let assertionType = KeepAwakeScope.display.assertionType

    public private(set) var assertionID: IOPMAssertionID?

    private init(id: IOPMAssertionID) { self.assertionID = id }

    /// Creates a `PreventUserIdleDisplaySleep` assertion named `reason` (default
    /// ``KeepAwake/defaultAssertionName``).
    public static func acquire(reason: String) -> Result<MacKeepAwakeHold, KeepAwakeError> {
        acquire(scope: .display, reason: reason)
    }

    static func acquire(scope: KeepAwakeScope, reason: String) -> Result<MacKeepAwakeHold, KeepAwakeError> {
        let name = scope.assertionName(reason)
        var id: IOPMAssertionID = 0
        let kr = IOPMAssertionCreateWithName(
            scope.assertionType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &id
        )
        guard kr == kIOReturnSuccess else {
            return .failure(.failed("IOPMAssertionCreateWithName failed (IOReturn \(kr))"))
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
