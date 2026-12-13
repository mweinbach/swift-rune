/// Android trim levels are not monotonic in severity. In particular a UI-hidden
/// notice is less disruptive than a foreground critical-memory warning.
public enum AndroidTrimMemoryAction: Int, Equatable, Comparable, Sendable {
    case soft, rest, uiHidden, pressure

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public static func classify(_ level: Int32) -> Self? {
        switch level {
        case ..<5: nil
        case 5..<10: .soft
        case 10..<15: .rest
        case 15..<20: .pressure
        case 20..<40: .uiHidden
        default: .pressure
        }
    }

    public var releaseAll: Bool { self == .uiHidden || self == .pressure }
    public var invokeOnRest: Bool { self != .soft }
    public var invokeMemoryWarning: Bool { self == .pressure }
}

extension Runtime {
    @discardableResult
    func androidTrimMemory(_ action: AndroidTrimMemoryAction, at time: Double,
                           warning: ((inout State, inout Tx) -> Bool)?) -> Bool {
        if action.releaseAll {
            dropImages()
            if !liveVisible { dropHiddenMasks() }
            companions.gpu.releaseDamage = true
        }
        if action.invokeOnRest {
            rest(at: time)
        } else {
            trimUnused()
        }
        var changed = false
        if action.invokeMemoryWarning, let warning { changed = updateIf(at: time, warning) }
        return changed || isStale
    }
}

#if os(Android) && canImport(CRuneAndroid)
extension PortableGLRenderer {
    /// Driven by the host's EGL poll turn. Memory notifications from Android
    /// arrive independently of draws and may have another view's context current.
    func trimAndroidMemory(_ action: AndroidTrimMemoryAction) {
        guard action != .soft else { trimUnused(); return }
        giveBackForWindowRest(all: action.releaseAll)
        if action.releaseAll {
            releaseDamageCopy()
            trimUploads()
        }
    }
}
#endif
