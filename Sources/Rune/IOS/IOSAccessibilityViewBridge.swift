import Foundation

// MARK: - View-level iOS accessibility gestures (`platform/ios/accessibility.rs`, upstream f64ce275d)
//
// `view_accessibility_escape` / `view_accessibility_scroll` for hosts that keep their own UIKit
// element hierarchy (RuneIOSView's `UIKitAccessibilityMapper` containers) instead of
// `IOSAccessibilityHost`'s flat list: each call projects the current tree once and answers from it.

public extension Runtime {
    /// UIKit `accessibilityPerformEscape` on the host view (`dispatch_a11y_escape`): sends Escape
    /// through `sendEscape`; an open modal dialog always consumes the gesture.
    @discardableResult
    func iosAccessibilityPerformEscape(sendEscape: () -> Bool) -> Bool {
        var tree = IOSAccessibilityTreeState()
        _ = tree.apply(root: nativeAccessibilitySnapshot())
        let hadModal = tree.hasModal
        let sent = sendEscape()
        return hadModal || sent
    }

    /// UIKit `accessibilityScroll(_:)` (`dispatch_a11y_scroll`): pages the scroll container of
    /// `target` (a runtime path or element id, e.g. the VoiceOver-focused element), else of the
    /// Rune-focused element, else the first scroll container in reading order. Returns whether a
    /// page scroll ran; the host then posts `UIAccessibility.Notification.pageScrolled`.
    @discardableResult
    func iosAccessibilityScroll(target: String?, rawDirection: Int, at now: Double = 0) -> Bool {
        var tree = IOSAccessibilityTreeState()
        _ = tree.apply(root: nativeAccessibilitySnapshot())
        let resolved = target.flatMap { id in tree.element(forNode: id)?.nodeID ?? tree.element(identifier: id)?.nodeID }
        guard let request = tree.scrollRequest(resolved, rawDirection: rawDirection) else { return false }
        return performIOSAccessibilityRequest(request, targetFrame: tree.frame(ofNode: request.target), at: now)
    }
}
