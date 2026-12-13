import Foundation
#if os(Windows) || os(Linux)
import Synchronization
#endif

extension SystemAccent {
    static func fromSRGBA(_ rgba: SIMD4<UInt8>) -> Color {
        Color.rgba8(rgba.x, rgba.y, rgba.z, rgba.w)
    }

    /// COLORREF is 0x00BBGGRR. WinRT's separate alpha channel does
    /// not participate in the sRGB transfer function.
    static func fromColorRef(_ packed: UInt32) -> Color {
        fromSRGBA([UInt8(truncatingIfNeeded: packed), UInt8(truncatingIfNeeded: packed >> 8),
                   UInt8(truncatingIfNeeded: packed >> 16), 255])
    }

    static func fromWindows(lightDark1: SIMD4<UInt8>?, darkLight2: SIMD4<UInt8>?,
                            selectionColorRef: UInt32? = nil) -> SystemAccent? {
        guard let lightDark1, let darkLight2 else { return nil }
        let result = Self(lightAccent: fromSRGBA(lightDark1), darkAccent: fromSRGBA(darkLight2))
        guard let selectionColorRef else { return result }
        let selection = fromColorRef(selectionColorRef)
        return result.withSelection(light: selection, dark: selection)
    }
}

/// Cache a sampled preference, including a successfully read "unknown"
/// result. Platform calls run outside the lock to permit reentrant settings
/// notifications from WinRT and AppKit.
final class DesktopAppearanceCache<Value: Equatable & Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Value?
    #if os(Windows) || os(Linux)
    private let published = Atomic<UInt64>(0)
    var paintGeneration: UInt64 { published.load(ordering: .acquiring) }
    #else
    var paintGeneration: UInt64 { lock.withLock { generation } }
    #endif
    private var generation: UInt64 = 0

    private func publishLocked(_ value: Value) {
        current = value
        generation &+= 1
        if generation == 0 { generation = 1 }
        #if os(Windows) || os(Linux)
        published.store(generation, ordering: .releasing)
        #endif
    }

    func getOrInit(_ read: () -> Value) -> Value {
        if let known = lock.withLock({ current }) { return known }
        let initial = read()
        return lock.withLock {
            if let known = current { return known }
            publishLocked(initial)
            return initial
        }
    }

    @discardableResult
    func store(_ value: Value) -> Bool {
        lock.withLock {
            if let current, current == value { return false }
            let changed = current != nil
            publishLocked(value)
            return changed
        }
    }

    @discardableResult
    func refresh(if shouldRefresh: Bool, read: () -> Value?) -> Bool {
        guard shouldRefresh, let next = read() else { return false }
        return store(next)
    }
}

/// One stamp per owning window. Leave the stamp uncached if a settings
/// notification published a new value while this window was sampling it.
struct DesktopPreferenceStamp {
    private var last: UInt64 = 0

    mutating func sample<Value>(_ source: DesktopAppearanceCache<Value>, read: () -> Value) -> Value? {
        let before = source.paintGeneration
        if before != 0 && before == last { return nil }
        let value = read()
        last = before != 0 && before == source.paintGeneration ? before : 0
        return value
    }
}

extension SystemScrollBars {
    static func resolveWindows(autoHide: Bool?, dynamic: UInt32?) -> SystemScrollBars {
        let overlay = autoHide ?? (dynamic != 0)
        return SystemScrollBars(bars: overlay ? .whenScrolling : .always)
    }
}

extension Runtime {
    @discardableResult
    func syncDesktopPalette(_ accent: SystemAccent, bars: SystemScrollBars) -> Bool {
        guard systemAccent() != accent || systemScrollBars() != bars.bars ||
              systemScrollerOverlay() != bars.scrollerOverlay || systemScrollerJumps() != bars.jumpToClick
        else { return false }
        setSystemAccent(accent)
        setSystemScrollBars(bars.bars)
        setSystemScrollerOverlay(bars.scrollerOverlay)
        setSystemScrollerJumps(bars.jumpToClick)
        return true
    }
}
