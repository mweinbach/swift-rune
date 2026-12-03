import Foundation
import RuneMotion
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

// Status-bar tap scroll-to-top for `RuneIOSView` (upstream e130c780c:
// `crates/rune/src/platform/ios/view/top.rs`, `runtime/scroll/offset.rs::scroll_to_top`,
// `runtime/input/api.rs::Runtime::scroll_to_top`).
//
// UIKit dispatches status-bar taps by searching the key window for a single visible
// `UIScrollView` with `scrollsToTop == YES` whose `contentOffset.y > 0`, then asking its
// delegate `scrollViewShouldScrollToTop:`. `RuneIOSView` hosts a transparent, non-interactive
// 1 pt-tall sentinel `UIScrollView` spanning the top edge; when UIKit asks it to scroll to top,
// the delegate forwards `.scrollToTop` into Rune and returns `false` so the sentinel stays armed
// at `contentOffset.y = 1`.

/// Geometry of the status-bar scroll-to-top sentinel (`top.rs`), kept pure for tests.
public enum IOSScrollTop {
    /// Sentinel height in points.
    public static let sentinelHeight: Double = 1
    /// Sentinel content height: one point taller than its frame so it can scroll.
    public static let contentHeight: Double = 2
    /// The armed content offset (`contentOffset.y = 1`), so UIKit sees it as scrolled down.
    public static let armedOffsetY: Double = 1

    /// The sentinel's frame width for a view `width` points wide (at least 1 pt).
    public static func sentinelWidth(forViewWidth width: Float) -> Double {
        Double(Swift.max(width.isFinite ? width : 1, 1))
    }
}

extension Runtime {
    /// `scroll_to_top_target`: the nearest vertical scroll ancestor of the focused element
    /// (including the focused element itself) with room above its offset (`offset > 0.5`), else
    /// the largest-area vertical scroll container currently scrolled down.
    internal func scrollToTopTarget() -> Int? {
        func canScrollUp(_ i: Int) -> Bool {
            let node = flatNodes[i]
            guard node.el.layout.scrollAxes.contains(.vertical) else { return false }
            let maxY = scrollMaxExtents[node.path]?.y ?? 0
            let offsetY = scrollOffsets[node.path]?.y ?? 0
            return maxY > 0.5 && offsetY > 0.5
        }
        if let focused = focusedPath.flatMap({ nodeByPath[$0] }) {
            var cursor: Int? = focused
            while let i = cursor, flatNodes.indices.contains(i) {
                if canScrollUp(i) { return i }
                cursor = flatNodes[i].parentIndex
            }
        }
        var best: (index: Int, area: Float)?
        for i in flatNodes.indices where canScrollUp(i) {
            let rect = flatNodes[i].targetRect
            let area = Swift.max(rect.width, 0) * Swift.max(rect.height, 0)
            if best.map({ area > $0.area }) ?? true { best = (i, area) }
        }
        return best?.index
    }

    /// Scrolls the focused element's enclosing vertical scroll container (or, when no focused
    /// ancestor is scrolled down, the largest visible scrolled-down vertical scroll container)
    /// back to `y = 0`, gliding on `MotionTokens.GLIDE` unless reduced motion is active (such as
    /// an iOS status-bar tap). Returns `true` when a container moved or started gliding.
    @discardableResult
    public func scrollToTop() -> Bool {
        guard let index = scrollToTopTarget() else { return false }
        let path = flatNodes[index].path
        applyScrollOffsetRequest(path: path, x: nil, y: 0, glide: MotionTokens.GLIDE, cut: false,
                                 animNow: currentTime, recordJump: true)
        waker.wake()
        return true
    }
}

#if canImport(UIKit) && os(iOS)
/// Transparent `scrollsToTop` sentinel `UIScrollView` + delegate attached to `RuneIOSView`
/// (`ScrollToTopSentinel`).
@MainActor
final class IOSScrollTopSentinel: NSObject, UIScrollViewDelegate {
    private(set) var scrollView: UIScrollView?
    private let onScrollToTop: @MainActor () -> Void

    init(onScrollToTop: @escaping @MainActor () -> Void) {
        self.onScrollToTop = onScrollToTop
        super.init()
    }

    /// Creates and attaches the sentinel as a subview of `view`.
    func attach(to view: UIView) {
        guard scrollView == nil else { return }
        let width = IOSScrollTop.sentinelWidth(forViewWidth: Float(view.bounds.width))
        let sv = UIScrollView(frame: CGRect(x: 0, y: 0, width: width, height: IOSScrollTop.sentinelHeight))
        sv.scrollsToTop = true
        sv.isScrollEnabled = true
        sv.bounces = false
        sv.showsVerticalScrollIndicator = false
        sv.showsHorizontalScrollIndicator = false
        sv.isUserInteractionEnabled = false
        sv.isOpaque = false
        sv.backgroundColor = nil
        sv.accessibilityElementsHidden = true
        sv.contentInsetAdjustmentBehavior = .never
        sv.contentSize = CGSize(width: width, height: IOSScrollTop.contentHeight)
        sv.contentOffset = CGPoint(x: 0, y: IOSScrollTop.armedOffsetY)
        sv.delegate = self
        view.addSubview(sv)
        scrollView = sv
    }

    /// Keeps the sentinel spanning the full width of the view so status-bar taps anywhere along
    /// the top edge hit it (including on iPad / landscape).
    func syncWidth(_ viewWidth: Float) {
        guard let sv = scrollView else { return }
        let width = IOSScrollTop.sentinelWidth(forViewWidth: viewWidth)
        sv.frame = CGRect(x: 0, y: 0, width: width, height: IOSScrollTop.sentinelHeight)
        sv.contentSize = CGSize(width: width, height: IOSScrollTop.contentHeight)
        sv.contentOffset = CGPoint(x: 0, y: IOSScrollTop.armedOffsetY)
    }

    /// Detaches the delegate and removes the sentinel during teardown.
    func teardown() {
        scrollView?.delegate = nil
        scrollView?.removeFromSuperview()
        scrollView = nil
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        onScrollToTop()
        // Leave `contentOffset.y = 1` armed for future taps.
        return false
    }
}
#endif
