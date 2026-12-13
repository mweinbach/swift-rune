import Foundation

// MARK: - Per-list remount eligibility (`runtime/commit/remount/eligibility.rs`, upstream 8a40d5952)
//
// Upstream remounts each eligible `virtual_rows` / `virtual_items` container in place on its
// retained Taffy tree, so a list whose node shape that incremental path cannot preserve blocks the
// cheap `CommitKind::Remount`. 8a40d5952 made that check per list: only a list whose window wants
// to move can force a full rebuild, an untouched ineligible list in another pane no longer does,
// a `virtual_rows` list placed directly in a `scroll_xy()` viewport remounts, and a scroll-only
// commit that falls back names the blocking list once in debug builds.
//
// Swift's remount (`tryVirtualRemountPass`) re-expands the whole retained view tree with every
// mounted row reused, so most of upstream's node-shape blockers (`.scroll(..)` on the list node,
// direct child of a growth stack, a horizontally scrolling `virtual_items` container, eager
// `virtualize` lists, direct `scroll_xy` lists) never apply: those lists remount here as they do
// upstream after this commit. The one list-specific fallback Swift keeps is a row entering its
// window that holds a nested virtual list or `virtual_items` container; that is reported through
// the same `RemountBlocker` / `PerfWarn.virtualRemountFallback` channel.

/// Why a single virtual list or `virtual_items` container cannot remount in place
/// (`eligibility::RemountBlocker`).
public enum RemountBlocker: Sendable, Equatable, CaseIterable {
    /// Eager `El.virtualize` list (or row source count mismatch): rows are built inside `view`.
    case eagerVirtualize
    /// Container node is missing, exiting, or combines unsupported modifiers.
    case listNode
    /// Direct child of a `.growth(..)` stack.
    case directInGrowth
    /// Scroll viewport is missing, sets `.growth(..)`, or does not scroll vertically.
    case scrollViewport
    /// `virtualRows` list contains a nested `virtualItems` container.
    case nestedVirtualItems
    /// `virtualItems` container itself scrolls horizontally (`scrollX` / `scrollXY`).
    case virtualItemsScrollX
    /// `virtualItems` container contains a nested virtual list or `virtualItems` container.
    case nestedVirtual
    /// Swift only: a row entering a `virtualRows` list's window holds a nested virtual list, which
    /// the retained-tree remount cannot expand without running `view` (upstream remounts nested
    /// `virtual_rows` recursively).
    case enteringRowNestsVirtual

    /// Debug warning reason when a scroll-only commit falls back to a full view rebuild because
    /// of this blocker (`RemountBlocker::warning`). `nil` for eager `El.virtualize`, which the
    /// overbuild warning already covers.
    public var warning: String? {
        switch self {
        case .eagerVirtualize:
            return nil
        case .listNode:
            return "the list element cannot be remounted in place (e.g. it also sets `.scroll(..)`)"
        case .directInGrowth:
            return "it is a direct child of a `.growth(..)` stack; wrap it in a plain container so its rows can remount without rebuilding the view"
        case .scrollViewport:
            return "its scroll viewport is missing, sets `.growth(..)`, or does not scroll vertically"
        case .nestedVirtualItems:
            return "it contains a nested `.virtual_items(..)` container"
        case .virtualItemsScrollX:
            return "the `.virtual_items(..)` container itself scrolls horizontally; put `.virtual_items(..)` on a child inside the scroll viewport so entering items can remount without rebuilding the view"
        case .nestedVirtual:
            return "the `.virtual_items(..)` container holds a nested virtual list"
        case .enteringRowNestsVirtual:
            return "a row entering its window holds a nested virtual list"
        }
    }
}

/// Result of checking whether a scroll-only commit can take `ResizeCommitKind.remount`
/// (`eligibility::RemountCheck`).
public enum RemountCheck: Sendable, Equatable {
    /// Every list needing a window shift can remount in place.
    case ready
    /// A window-wide precondition failed (hot reload, changed state, a moved read, etc.).
    case globalBlocked
    /// A list that needs a window shift is blocked.
    case listBlocked(path: String, blocker: RemountBlocker)
}

/// Commit-path counters behind `FrameStats.rebuilds/relayouts/remounts` plus the remount
/// fallback a commit last hit.
internal struct VirtualRemountDiagnostics: Sendable {
    var rebuilds: UInt64 = 0
    var relayouts: UInt64 = 0
    var remounts: UInt64 = 0
    var bounded: UInt64 = 0
    var blockers = RemountBlockerCounts()
    /// The shortcut kind the commit pass in flight applied (`Measured::kind`), or `.rebuild`.
    var appliedKind: ResizeCommitKind = .rebuild
    /// The list a remount attempt in flight fell back on, with the reason.
    var blocker: (path: String, blocker: RemountBlocker)? = nil

    /// Counts one finished commit (`apply.rs`: `match kind { .. }`). A commit that ran `view`
    /// on any of its passes is a rebuild, whatever shortcut it tried first.
    mutating func record(didRunView: Bool) {
        switch didRunView ? .rebuild : appliedKind {
        case .rebuild: rebuilds &+= 1
        case .relayout: relayouts &+= 1
        case .remount, .retained: remounts &+= 1
        }
        appliedKind = .rebuild
    }
}

extension PerfWarn {
    /// A virtual list at `path` shifted its window on a scroll-only commit (`CommitWhy.virtual`)
    /// but could not take the cheap remount path, forcing a full view rebuild
    /// (`perf_warn::virtual_remount_fallback`).
    public static func virtualRemountFallback(path: String, reason: String) {
        warnOnce(site: "remount-fallback \(path)") {
            "virtual list \"\(path)\" forced a full view rebuild on scroll instead of remounting: \(reason)"
        }
    }
}

extension Runtime {
    /// Checks whether a scroll-only commit can take `.remount` (`RuntimeCore::remount_check`).
    ///
    /// Window-wide preconditions are those of `nextCommitKind`. Swift remounts every list in one
    /// re-expansion of the retained tree, so no list is blocked by its own node shape; a list is
    /// reported only after a remount attempt fell back on it (a row entering its window holds a
    /// nested virtual list).
    public func remountCheck(tx: Tx = Tx()) -> RemountCheck {
        guard !activeVirtualPaths.isEmpty || !windowedItems.live.isEmpty, nextCommitKind(tx: tx) == .remount else { return .globalBlocked }
        if let blocked = virtualRemountDiagnostics.blocker {
            return .listBlocked(path: blocked.path, blocker: blocked.blocker)
        }
        return .ready
    }

    /// Records the list a remount pass fell back on, from the expansion that hit it.
    internal func noteRemountBlocked(list path: String, row: borrowing El<State>) {
        guard virtualRemountDiagnostics.blocker == nil else { return }
        let reason: RemountBlocker = Self.treeContainsVirtualItems(row) ? .nestedVirtualItems : .enteringRowNestsVirtual
        virtualRemountDiagnostics.blocker = (path, reason)
    }

    private static func treeContainsVirtualItems(_ root: borrowing El<State>) -> Bool {
        if root._cold?.virtualItemsSource != nil { return true }
        var stack = root.children
        while let el = stack.popLast() {
            if el._cold?.virtualItemsSource != nil { return true }
            stack.append(contentsOf: el.children)
        }
        return false
    }

    /// A planned remount fell back to running `view` (`measure_commit`'s debug warning): name the
    /// blocking list once when the commit was only for a virtual window's shift.
    internal func warnRemountFallback() {
        guard perfWatch.cause == CommitWhy.virtual,
              let blocked = virtualRemountDiagnostics.blocker,
              let reason = blocked.blocker.warning else { return }
        PerfWarn.virtualRemountFallback(path: blocked.path, reason: reason)
    }
}
