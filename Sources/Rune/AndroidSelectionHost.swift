import Foundation

/// One interface for both Android entry points. The page stack erases State, while
/// NativeActivity and RuneSurfaceView keep the typed Runtime for their lifetime.
protocol AndroidSelectionTarget: AnyObject {
    func touchSelectionSnapshot() -> TouchSelectionSnapshot?
    func touchHandleGrab(_ handle: TouchSelectionHandle, windowX: Float, windowY: Float) -> Bool
    func touchHandleDrag(windowX: Float, windowY: Float) -> Bool
    func touchHandleRelease()
    func takeTextMenu() -> PopupMenu?
    func resolveTextMenu(_ picked: String?) -> Bool
    func openSelectionTextMenu() -> Bool
}

extension Runtime: AndroidSelectionTarget {}

private protocol AndroidSelectionPage {
    var selectionTarget: (any AndroidSelectionTarget)? { get }
}

extension AndroidTypedPage: AndroidSelectionPage {
    var selectionTarget: (any AndroidSelectionTarget)? { underlyingRuntime }
}

extension AndroidPageStack {
    var topSelectionTarget: (any AndroidSelectionTarget)? {
        (topPage as? any AndroidSelectionPage)?.selectionTarget
    }
}

extension AndroidTouchSelectionSnapshot {
    init(_ value: TouchSelectionSnapshot) {
        func anchor(_ a: TouchHandleAnchor) -> AndroidHandleAnchor {
            AndroidHandleAnchor(x: a.x, top: a.top, bottom: a.bottom, visible: a.visible)
        }
        let kind: AndroidTouchSelectionKind = switch value.kind {
        case .fieldCaret: .fieldCaret
        case .fieldRange: .fieldRange
        case .selectableRange: .selectableRange
        }
        self.init(kind: kind, revision: value.revision, start: anchor(value.start),
                  end: value.end.map(anchor), contentRect: value.contentRect, canSelectAll: value.canSelectAll)
    }
}

extension AndroidSelectionHandleKind {
    var runtimeHandle: TouchSelectionHandle {
        switch self {
        case .start: .start
        case .end: .end
        case .caret: .caret
        }
    }
}

/// Serialized separately from the IME mirror. No document text crosses the
/// bridge when a handle moves, including when selecting a password.
struct AndroidSelectionPacket: Encodable, Equatable {
    let start, end, caret, magnifier: [Float]?
    let actions: Int32
    let suggestions: [String]
    let suggestionCodes: [Int32]
    let learnLabel: String?
    let rect: [Float]

    /// RuneView uses the suggestion array index as its action ID. Encode a
    /// missing slot as an empty label so later IDs remain stable across JNI.
    func guestLabels() -> (units: [UInt16], lengths: [Int32]) {
        var labels: [String] = []
        for (code, title) in zip(suggestionCodes, suggestions) {
            let slot = Int(code) - Int(AndroidToolbarActionCode.suggestionBase)
            guard (0..<AndroidToolbarActionCode.maxSuggestions).contains(slot) else { continue }
            while labels.count <= slot { labels.append("") }
            labels[slot] = title
        }
        labels.append(learnLabel ?? "")
        var units: [UInt16] = []
        var lengths: [Int32] = []
        for label in labels {
            guard let count = Int32(exactly: label.utf16.count) else { lengths.append(0); continue }
            lengths.append(count)
            units.append(contentsOf: label.utf16)
        }
        return (units, lengths)
    }

    init(_ value: AndroidSelectionPresentation, scale: Float) {
        func point(_ p: AndroidHandlePose) -> [Float] { [p.x, p.top, p.bottom] }
        let scaled = value.scaledToPixels(scale: scale)
        start = scaled.start.map(point)
        end = scaled.end.map(point)
        caret = scaled.caret.map(point)
        magnifier = scaled.magnifier.map { [$0.x, $0.y] }
        actions = scaled.toolbarActions.bits
        suggestions = scaled.toolbarSuggestions
        suggestionCodes = scaled.toolbarSuggestionCodes
        learnLabel = scaled.toolbarLearnLabel
        let r = scaled.toolbarRect
        rect = [r.x, r.y, r.z, r.w]
    }
}

extension AndroidSelectionEvent {
    private struct Point: Decodable { let x, y: Float }

    static func fromView(_ operation: String, id: Int32, data: Data, scale: Float,
                         now: Double) -> AndroidSelectionEvent? {
        switch operation {
        case "handleGrab", "handleMove":
            guard let point = try? JSONDecoder().decode(Point.self, from: data) else { return nil }
            let s = scale.isFinite && scale > 0 ? scale : 1
            let x = point.x / s, y = point.y / s
            guard x.isFinite, y.isFinite else { return nil }
            if operation == "handleMove" { return .handleMove(x: x, y: y) }
            guard let handle = AndroidSelectionHandleKind.fromJni(id) else { return nil }
            return .handleGrab(handle: handle, x: x, y: y)
        case "handleRelease": return .handleRelease(now: now)
        case "caretTap": return .caretHandleTapped(now: now)
        case "textToolbar": return .toolbarAction(code: id, now: now)
        default: return nil
        }
    }
}

/// Runs effects to completion before handing a presentation to Java. Opening
/// a toolbar may enqueue another text menu synchronously after a release.
/// Bound the recursion, and never deliver a late release to a newly shown page.
final class AndroidSelectionHost {
    private weak var owner: (any AndroidSelectionTarget)?
    private(set) var state = AndroidSelectionState()
    var presentation: AndroidSelectionPresentation { state.lastApplied }

    func reset() {
        owner?.touchHandleRelease()
        _ = owner?.resolveTextMenu(nil)
        owner = nil
        state = AndroidSelectionState()
    }

    private func sample(_ target: (any AndroidSelectionTarget)?, now: Double) -> AndroidSelectionEvent {
        let snapshot = target?.touchSelectionSnapshot().map(AndroidTouchSelectionSnapshot.init)
        var toolbar = target?.takeTextMenu().map {
            AndroidToolbarMenu.fromPopupMenu($0, canSelectAll: snapshot?.canSelectAll == true)
        }
        if toolbar?.isEmpty == true {
            // There is no action that Android can expose. Do not leave a
            // "showing" popup at the front of the runtime's FIFO.
            _ = target?.resolveTextMenu(nil)
            toolbar = nil
        }
        return .syncMenu(now: now, snapshot: snapshot, menu: toolbar)
    }

    @discardableResult
    func synchronize(_ target: (any AndroidSelectionTarget)?, now: Double) -> Bool {
        if owner !== target {
            let wasSuspended = state.suspended
            reset()
            owner = target
            if wasSuspended { _ = AndroidSelection.step(&state, event: .suspend) }
        }
        return handle(sample(target, now: now), target: target, now: now)
    }

    @discardableResult
    func handle(_ event: AndroidSelectionEvent, target: (any AndroidSelectionTarget)?, now: Double) -> Bool {
        switch event {
        case .suspend, .resume, .sync, .syncMenu, .tick: break
        default:
            guard owner === target, target != nil, !state.suspended else { return false }
        }
        if case .toolbarAction(let code, _) = event, code != AndroidToolbarActionCode.dismissed {
            if code >= AndroidToolbarActionCode.suggestionBase {
                guard presentation.toolbarSuggestionCodes.contains(code) else { return false }
            } else {
                guard code > 0 && code <= AndroidToolbarActionCode.learnSpelling,
                      presentation.toolbarActions.bits & (1 << (code - 1)) != 0 else { return false }
            }
        }
        var pending: AndroidSelectionEvent? = event
        var needsFrame = false
        for _ in 0..<4 {
            guard let current = pending else { break }
            pending = nil
            for effect in AndroidSelection.step(&state, event: current).array {
                switch effect {
                case let .grabHandle(handle, x, y):
                    if target?.touchHandleGrab(handle.runtimeHandle, windowX: x, windowY: y) == true {
                        needsFrame = true
                    } else {
                        // A selection can disappear between motion delivery
                        // and the frame that originally placed the handle.
                        pending = .sync(now: now, snapshot: nil, menu: nil)
                    }
                case let .moveHandle(x, y):
                    _ = target?.touchHandleDrag(windowX: x, windowY: y)
                    needsFrame = true
                case .releaseHandle:
                    owner?.touchHandleRelease()
                    needsFrame = true
                case .resolveTextMenu(let id):
                    _ = target?.resolveTextMenu(id)
                    needsFrame = true
                case .requestTextMenu:
                    if target?.openSelectionTextMenu() == true {
                        pending = sample(target, now: now)
                        needsFrame = true
                    }
                case .apply: break // Last presentation is on the reducer.
                }
            }
        }
        return needsFrame
    }
}
