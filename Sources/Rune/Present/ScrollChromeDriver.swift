/// A native scrollbar's last full paint. The pose renderer must prove the
/// thumb's identity and geometry before changing its GPU slot independently.
public struct VerticalNativeBarSnapshot: Sendable, Equatable {
    public var spec: VerticalNativeChromeSpec
    public var visible: Bool
    public var overlay: Bool

    public init(spec: VerticalNativeChromeSpec, visible: Bool, overlay: Bool) {
        self.spec = spec
        self.visible = visible
        self.overlay = overlay
    }
}

public protocol ScrollChromeDriver {
    func onNormalScroll(_ at: ScrollPos, scrolled: Bool, instant: Bool, now: Double)
    func snapshotVerticalNative(now: Double) -> VerticalNativeBarSnapshot?
    func commitPoseScroll(_ at: ScrollPos, slotLocalRect: SIMD4<Float>, thumbLocalRect: SIMD4<Float>,
                          overlay: Bool, now: Double)
    /// A pose-only scroll can keep an overlay up after the pointer leaves.
    func postPoseHoldWake(at now: Double) -> Double?
    @discardableResult func pollExpiredPoseHold(at now: Double) -> Bool
}

extension ScrollChromeDriver {
    public func postPoseHoldWake(at now: Double) -> Double? { nil }
    @discardableResult public func pollExpiredPoseHold(at now: Double) -> Bool { false }
}

/// Class drivers already have stable identity. Keep value drivers in a
/// reference for the lifetime of the binding so an unchanged frame never
/// looks like a fresh subscription.
private final class BoundScrollChrome: ScrollChromeDriver {
    private let driver: any ScrollChromeDriver

    init(_ driver: any ScrollChromeDriver) { self.driver = driver }

    func onNormalScroll(_ at: ScrollPos, scrolled: Bool, instant: Bool, now: Double) {
        driver.onNormalScroll(at, scrolled: scrolled, instant: instant, now: now)
    }

    func postPoseHoldWake(at now: Double) -> Double? { driver.postPoseHoldWake(at: now) }
    func pollExpiredPoseHold(at now: Double) -> Bool { driver.pollExpiredPoseHold(at: now) }

    func snapshotVerticalNative(now: Double) -> VerticalNativeBarSnapshot? {
        driver.snapshotVerticalNative(now: now)
    }

    func commitPoseScroll(_ at: ScrollPos, slotLocalRect: SIMD4<Float>, thumbLocalRect: SIMD4<Float>,
                          overlay: Bool, now: Double) {
        driver.commitPoseScroll(at, slotLocalRect: slotLocalRect, thumbLocalRect: thumbLocalRect,
                                overlay: overlay, now: now)
    }
}

extension PathBind {
    /// Two bars observing the same viewport cannot independently own the
    /// thumb slot. Preserve their normal observer order in that case.
    @discardableResult
    public func nativeScrollChrome(_ driver: any ScrollChromeDriver) -> Self {
        if let previous = scrollChrome {
            scrollChrome = nil
            for observer in [previous, driver] {
                onScrollOffset { position in
                    let watch = scrollWatchState()
                    observer.onNormalScroll(position, scrolled: watch.scrolled, instant: watch.instant, now: watch.now)
                }
            }
        } else {
            scrollChrome = type(of: driver) is AnyClass ? driver : BoundScrollChrome(driver)
        }
        return self
    }
}
