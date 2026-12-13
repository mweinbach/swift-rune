import Foundation

struct IOSEditMenuActions: OptionSet, Sendable {
    let rawValue: UInt32
    static let cut = Self(rawValue: 1 << 0)
    static let copy = Self(rawValue: 1 << 1)
    static let paste = Self(rawValue: 1 << 2)
    static let selectAll = Self(rawValue: 1 << 3)
    static let undo = Self(rawValue: 1 << 4)
    static let redo = Self(rawValue: 1 << 5)

    private static let order: [(Self, IOSEditAction)] = [
        (.cut, .cut), (.copy, .copy), (.paste, .paste), (.selectAll, .selectAll), (.undo, .undo), (.redo, .redo)
    ]

    static func live(_ context: IOSEditContext, history: Bool = false) -> Self {
        var result: Self = []
        for (bit, action) in order where history || (action != .undo && action != .redo) {
            if IOSEditActions.canPerform(action, in: context) { result.insert(bit) }
        }
        return result
    }

    static func fromPopup(_ popup: PopupMenu, canSelectAll: Bool) -> Self {
        var result: Self = []
        for (bit, action) in order {
            guard let id = action.popupID, action != .selectAll || canSelectAll else { continue }
            if popup.findItem(id: id)?.enabled == true { result.insert(bit) }
        }
        return result
    }

    var ordered: [IOSEditAction] {
        Self.order.compactMap { bit, action in contains(bit) ? action : nil }
    }
}

extension IOSEditAction {
    var popupID: String? {
        switch self {
        case .cut, .copy, .paste: rawValue
        case .selectAll: "select-all"
        case .undo, .redo: nil
        }
    }
}

/// The menu targets a UIKit origin/size rectangle in logical points. Only
/// TouchSelectionSnapshot.contentRect uses the four-edge convention.
struct IOSEditMenuAnchor: Equatable, Sendable {
    let rect: SIMD4<Float>
    let source: Vec2

    init(snapshot: TouchSelectionSnapshot?, caret: SIMD4<Float>, viewport: Vec2) {
        var raw = IOSFieldTouch.caretRect(caret)
        if let snapshot {
            let box = snapshot.contentRect
            if box.z > box.x || box.w > box.y {
                raw = SIMD4(box.x, box.y, max(2, box.z - box.x), max(18, box.w - box.y))
            } else if snapshot.start.visible {
                let a = snapshot.start
                raw = SIMD4(a.x, a.top, 2, max(18, a.bottom - a.top))
            }
        }
        let maxX = viewport.x.isFinite && viewport.x > 0 ? viewport.x : max(0, raw.x + raw.z)
        let maxY = viewport.y.isFinite && viewport.y > 0 ? viewport.y : max(0, raw.y + raw.w)
        let x = min(max(0, raw.x), maxX), y = min(max(0, raw.y), maxY)
        let right = min(max(x, raw.x + raw.z), maxX), bottom = min(max(y, raw.y + raw.w), maxY)
        rect = SIMD4(x, y, max(2, right - x), max(18, bottom - y))
        source = Vec2(x + (right - x) / 2, y)
    }

    func moved(from old: Self) -> Bool {
        (0..<4).contains { abs(rect[$0] - old.rect[$0]) > 1 }
    }
}

struct IOSEditMenu: Equatable, Sendable {
    struct Presentation: Equatable, Sendable {
        let anchor: IOSEditMenuAnchor
        let actions: IOSEditMenuActions
    }

    enum Event: Equatable, Sendable {
        case show(Presentation, pendingPopup: Bool)
        case toggle(Presentation)
        case sync(Presentation)
        case hide
        case dismissed
        case picked(IOSEditAction)
    }

    enum Effect: Equatable, Sendable {
        case present(Presentation)
        case move(Presentation)
        case dismiss
        case resolvePopup(String?)
        case perform(IOSEditAction)
    }

    private(set) var visible: Presentation?
    private(set) var pendingPopup = false

    mutating func step(_ event: Event) -> Effects<Effect> {
        var out = Effects<Effect>()
        switch event {
        case let .show(next, pending):
            if next.actions.isEmpty {
                if pending { out.push(.resolvePopup(nil)) }
                out.append(contentsOf: step(.hide))
            } else {
                if pendingPopup && !pending { out.push(.resolvePopup(nil)) }
                visible = next
                pendingPopup = pending
                out.push(.present(next))
            }
        case .toggle(let next):
            return visible == nil ? step(.show(next, pendingPopup: false)) : step(.hide)
        case .sync(let next):
            guard let current = visible else { break }
            if next.actions.isEmpty { return step(.hide) }
            if current.actions != next.actions {
                visible = next
                out.push(.present(next))
            } else if next.anchor.moved(from: current.anchor) {
                visible = next
                out.push(.move(next))
            }
        case .hide, .dismissed:
            guard visible != nil else { break }
            if pendingPopup { out.push(.resolvePopup(nil)) }
            if event == .hide { out.push(.dismiss) }
            visible = nil
            pendingPopup = false
        case .picked(let action):
            if pendingPopup, let id = action.popupID {
                out.push(.resolvePopup(id))
            } else {
                if pendingPopup { out.push(.resolvePopup(nil)) }
                out.push(.perform(action))
            }
            visible = nil
            pendingPopup = false
        }
        return out
    }
}
