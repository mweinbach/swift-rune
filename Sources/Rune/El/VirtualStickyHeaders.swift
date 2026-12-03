import Foundation

// MARK: - Sticky section headers across virtual rows (`El::virtual_sticky_headers`, upstream 4cea3d170)

extension El {
    /// Marks the given 0-based row indices in a virtual list (`El.virtualRows` or `El.virtualize`)
    /// as sticky section headers (`El::virtual_sticky_headers`).
    ///
    /// Each marked row sticks to the top of its scroll viewport across every row of its section
    /// (up to the next marked header, or the end of the list for the last section), even after
    /// scrolling far past the header's own index so it leaves the normal mounted window. As the
    /// next section's header rises from below, it smoothly pushes the active header out of view,
    /// matching iOS `UITableView` and CSS `position: sticky`.
    ///
    /// A marked header row automatically receives `stickyTop(0)` if it does not already set one;
    /// setting `stickyTop`, `stickyTopShowing`, `stuckShadow`, `stuckFade` or `stuckReveal` on the
    /// header row element customizes its inset and visuals. Indices may be passed in any order;
    /// duplicates and out-of-bounds indices are ignored.
    public func virtualStickyHeaders<S: Sequence>(_ headers: S) -> Self where S.Element == Int {
        var indices = Array(Set(headers.filter { $0 >= 0 }))
        indices.sort()
        var copy = self
        copy.virtualStickyHeaderRows = indices.isEmpty ? nil : indices
        return copy
    }

    /// Variadic form of `virtualStickyHeaders(_:)`.
    public func virtualStickyHeaders(_ headers: Int...) -> Self {
        virtualStickyHeaders(headers)
    }

    /// Sorted, deduplicated sticky header rows (`ElCold::virtual_sticky_headers`).
    internal var virtualStickyHeaderRows: [Int]? {
        get { _cold?.runtimeExtras["virtualStickyHeaders"] as? [Int] }
        set { ensureCold().runtimeExtras["virtualStickyHeaders"] = newValue }
    }

    /// Prepares a virtual row marked by `virtualStickyHeaders` (`virtual_rows::prepare_sticky_row`):
    /// ensures it sticks to the top (preserving an explicit `stickyTop(inset)` / stuck visuals on
    /// the row), and when `pinnedOutOfWindow` is `(top, padLeft, padRight)`, places it out of flow
    /// at its exact logical `top` inside the list so the window's spacers and flex gaps stay as
    /// they are.
    internal mutating func prepareStickyRow(pinnedOutOfWindow: (top: Float, padLeft: Float, padRight: Float)?) {
        if stickyConfig?.edge == nil {
            var cfg = stickyConfig ?? StickyConfig()
            cfg.edge = .top(0)
            cfg.inset = 0
            stickyConfig = cfg
            layout.sticky = .top(0)
        }
        if let pin = pinnedOutOfWindow {
            layout.isAbsolute = true
            layout.pinLeft = pin.padLeft
            layout.pinTop = pin.top
            layout.pinRight = pin.padRight
            layout.pinBottom = nil
            if (pin.padLeft > 0 || pin.padRight > 0), layout.width == .fraction(1.0) {
                layout.width = .auto
            }
        }
    }
}
