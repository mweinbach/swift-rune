import Foundation
import RuneTaffy

/// Debug-only layout warnings for mistakes that lay out without error but look broken.
/// Port of `crates/rune/src/runtime/commit/layout_diagnostics.rs`.
public enum LayoutDiagnostics {
    private final class Sites: @unchecked Sendable {
        private let lock = NSLock()
        private var reported: [String: String] = [:]

        func insert(_ site: String, path: String) -> Bool {
            lock.withLock {
                guard reported[site] == nil else { return false }
                reported[site] = path
                return true
            }
        }

        func contains(_ needle: String) -> Bool {
            lock.withLock {
                reported.contains { $0.key.contains(needle) || $0.value.contains(needle) }
            }
        }

        func clear() { lock.withLock { reported.removeAll() } }
    }

    private static let process = Sites()
    @TaskLocal private static var scoped: Sites?
    private static var warnings: Sites { scoped ?? process }

    /// An isolated scope lets concurrent tests exercise the same source location.
    static func withIsolatedWarnings<Result>(_ body: () throws -> Result) rethrows -> Result {
        try $scoped.withValue(Sites(), operation: body)
    }

    /// Deduplicate by the viewport builder's call site, falling back to
    /// the element path for directly constructed layout styles.
    static func checkCollapsedScrolls<State>(
        nodes: [Runtime<State>.FlatNode],
        warnHandler: ((String) -> Void)? = nil
    ) {
        func warnOnce(_ key: String, _ message: String, path: String = "") {
            guard warnings.insert(key, path: path) else { return }
            if let warnHandler {
                warnHandler(message)
            } else {
                #if DEBUG
                RuneStandardIO.error(message + "\n")
                #endif
            }
        }

        for i in nodes.indices {
            let n = nodes[i]
            let style = n.el.layout
            if style.wholeRows && (!style.isWholeRowsColumn || style.forcesHorizontalFlexRow(childCount: n.el.children.count)) {
                warnOnce("whole-rows-dir:\(n.path)", "rune: .wholeRows() on \(n.path) requires a non-wrapping flex column. (debug builds only)")
            }
            guard !style.scrollAxes.isEmpty else { continue }
            func callSite() -> String {
                #if DEBUG
                if let site = n.el._cold?.scrollRegistration { return site.location }
                #endif
                return n.path
            }

            if n.el.growthSpec != nil {
                let site = callSite()
                let msg = "rune: scroll viewport \(n.path) (.scroll at \(site)) also sets .growth(..); "
                    + "put .growth(..) on a child column inside .scroll(..) so the viewport box "
                    + "does not take the stack's presented height. (debug builds only)"
                warnOnce("growth:\(site)", msg, path: n.path)
            }

            // Flat layout is preorder. Stop at the next sibling and skip
            // nested descendants without allocating a direct-child array.
            let short = style.scrollAxes.contains(.vertical) && n.targetRect.height < 0.5
            var content: Float = 0
            var firstStack: Int?
            var followed = false
            var child = i + 1
            while child < nodes.count, let parent = nodes[child].ancestorIndex, parent >= i {
                if parent == i {
                    if short { content = max(content, nodes[child].localRect.bottom) }
                    if firstStack != nil {
                        followed = true
                        if !short { break }
                    } else if nodes[child].el.growthSpec != nil {
                        firstStack = child
                    }
                }
                child += 1
            }
            if followed, let firstStack {
                let site = callSite()
                let gNode = nodes[firstStack]
                let msg = "rune: growth stack \(gNode.path) inside scroll viewport \(n.path) (.scroll at \(site)) "
                    + "has sibling elements after it; a growth stack must be the last (or only) "
                    + "child of its scroll viewport so nothing below it overlaps its growing rows. (debug builds only)"
                warnOnce("growth-sibling:\(site)", msg, path: n.path)
            }

            guard short, content >= 0.5 else { continue }

            var up: Int? = i
            var collapsed = false
            while let cur = up {
                let curNode = nodes[cur]
                let isGrown = curNode.el.layout.flexGrow > 0.0 && curNode.el.layout.flexBasis == .points(0)
                if isGrown && curNode.targetRect.height < 0.5 {
                    collapsed = true
                    break
                }
                up = curNode.ancestorIndex
            }
            guard collapsed else { continue }
            let site = callSite()

            let msg = "rune: scroll viewport \(n.path) (.scroll at \(site)) is 0 pt tall inside a .grow() container "
                + "while its content is \(content) pt. .grow() sets flex-basis 0, so it only fills space a "
                + "bounded parent leaves: bound an ancestor's height (.h(..), .h_full()) or set .min_h(..), "
                + "and put .min_h(0.0) on nested flex columns. (debug builds only)"
            warnOnce(site, msg, path: n.path)
        }
    }

    /// Returns whether any recorded warning site contains `needle`.
    public static func hasWarned(matching needle: String) -> Bool {
        warnings.contains(needle)
    }

    /// Resets deduplicated warning sites (for test isolation).
    public static func resetWarnedSitesForTesting() {
        warnings.clear()
    }
}
