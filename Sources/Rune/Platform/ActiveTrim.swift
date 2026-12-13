import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

extension App {
    /// Runs on the desktop or browser UI thread after unused caches are trimmed
    /// during sustained drawing. Returning true invalidates the view. The
    /// callback replaces the previous active-trim hook and is separate from rest.
    public func onActiveTrim(_ hook: @escaping (inout State, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.onActiveTrimHook = hook
        return copy
    }

    public func clearOnActiveTrim() -> Self {
        var copy = self
        copy.onActiveTrimHook = nil
        return copy
    }
}

extension AppWindowSpec {
    /// Overrides the hook inherited from the app for this window only.
    public func onActiveTrim(_ hook: @escaping (inout State, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.onActiveTrim = hook
        return copy
    }

    public func clearOnActiveTrim() -> Self {
        var copy = self
        copy.onActiveTrim = nil
        return copy
    }

    public func onRest(_ hook: @escaping (inout State, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.onRest = hook
        return copy
    }

    public func onMemoryWarning(_ hook: @escaping (inout State, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.onMemoryWarning = hook
        return copy
    }
}

extension Runtime {
    @discardableResult
    func trimWhileDrawing(at now: Double, hostSchedules: Bool = false) -> Bool {
        trimUnused()
        defer { scheduleHeapTrimIfRequested() }
        guard let onActiveTrim else { return false }
        return runRestHook(at: now, hostSchedules: hostSchedules, onActiveTrim)
    }

    func scheduleHeapTrimIfRequested() {
        #if os(Linux) && canImport(Glibc) && canImport(Dispatch)
        guard trimHeapAtRest else { return }
        WindowHeapTrim.shared.schedule(forceCHeap: trimCHeapAtRest)
        #endif
    }
}
