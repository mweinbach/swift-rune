// crates/rune/src/platform/ios/chrome.rs
// Portable values also serve embedded UIKit controllers which host RuneIOSView
// directly instead of using RuneIOSViewController.
public struct IOSSystemChrome: Sendable, Equatable {
    public var orientationMask: UInt32
    public var hasOrientations: Bool
    public var statusBarHidden: Bool
    public var statusBarStyle: Int32
    public var homeIndicatorAutoHidden: Bool
    public var deferredSystemGestureEdges: UInt32

    public init(_ chrome: SystemChrome) {
        let mask = Self.orientationMask(chrome.orientations)
        orientationMask = mask ?? 0
        hasOrientations = mask != nil
        statusBarHidden = chrome.statusBarHidden
        switch chrome.statusBarStyle {
        case .auto: statusBarStyle = 0
        case .light: statusBarStyle = 1
        case .dark: statusBarStyle = 3
        }
        homeIndicatorAutoHidden = chrome.homeIndicatorAutoHidden
        deferredSystemGestureEdges = UInt32(chrome.deferredSystemGestureEdges.bits)
    }

    /// UIKit's landscape bits run in the opposite order to Rune's.
    static func orientationMask(_ mask: Orientations?) -> UInt32? {
        guard let mask, !mask.isEmpty else { return nil }
        var value: UInt32 = 0
        if mask.contains(.portrait) { value |= 1 << 1 }
        if mask.contains(.portraitUpsideDown) { value |= 1 << 2 }
        if mask.contains(.landscapeRight) { value |= 1 << 3 }
        if mask.contains(.landscapeLeft) { value |= 1 << 4 }
        return value
    }
}

internal struct IOSChromeUpdatePlan: Equatable {
    enum OrientationRefresh { case none, ios16, legacy }
    let statusBar: Bool
    let homeIndicator: Bool
    let deferredEdges: Bool
    let orientations: OrientationRefresh

    init(from previous: SystemChrome, to next: SystemChrome, supportsIOS16: Bool) {
        let diff = previous.diff(next)
        statusBar = diff.statusBar
        homeIndicator = diff.homeIndicator
        deferredEdges = diff.deferredEdges
        orientations = diff.orientations ? (supportsIOS16 ? .ios16 : .legacy) : .none
    }
}
