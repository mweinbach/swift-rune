import Foundation
import Rune
import RuneMotion

internal enum TableRowHeight: Equatable {
    case fixed(Float)
    case auto(min: Float)

    /// Distinguish a missing height provider from an individual row asking
    /// for measurement. A nonfinite override is also a request to measure.
    static func resolve(_ override: Float??, auto: Bool, fallback: Float) -> Self {
        guard let row = override else { return auto ? .auto(min: fallback) : .fixed(fallback) }
        guard let row, row.isFinite else { return .auto(min: fallback) }
        let height = max(0, row)
        return auto ? .auto(min: height) : .fixed(height)
    }
}

internal struct TableTreeVisuals {
    let column: Int
    let indent: Float
    let icon: SVGIcon
    let ink: Color
    let hover: Color
    let radius: Float
    let motion: Spring
    let hoverMotion: (Anim<Float>, Anim<Float>)?

    init(kit: Kit, columns: [TableCol], column: String?, indent: Float) {
        self.column = column.flatMap { id in columns.firstIndex { $0.id.utf8.elementsEqual(id.utf8) } } ?? 0
        self.indent = indent
        icon = kit.glyph.chevronDown
        ink = kit.c.iconMuted
        hover = kit.c.hover
        radius = kit.radius.sm
        motion = kit.motion.control
        hoverMotion = kit.motion.hover
    }
}

internal struct TableTreeRow<State> {
    let nesting: TableRowNesting
    let visuals: TableTreeVisuals
    let press: (inout State, inout Tx) -> Void

    func prepend(to base: El<State>) -> El<State> {
        var cell = base
        let indent = Float(nesting.depth) * visuals.indent
        if indent > 0 {
            cell = cell.child(el().key("indent").w(indent).minW(indent).h(0).a11yHidden())
        }
        var chevron: El<State> = el().key("chevron").size(16, 16).minW(16)
            .itemsCenter().justifyCenter().a11yHidden()
        if let open = nesting.expanded {
            let glyph: El<State> = icon(visuals.icon, size: 14).key("glyph").color(visuals.ink)
                .iconRotation(open ? 0 : -.pi / 2).mirrorInRtl().animate(visuals.motion)
            chevron = chevron.rounded(visuals.radius).cursor(.pointer).hover(visuals.hover)
                .focusable(false).preserveFocusOnPress(true).child(glyph).onPress(press)
            if let (enter, exit) = visuals.hoverMotion { chevron = chevron.tokenHoverMotion(enter, exit) }
        }
        return cell.child(chevron).child(el().key("tree-gap").w(4).minW(4).h(0).a11yHidden())
    }
}

/// Reads the current model for both a recycled row's disclosure button and
/// directional keys. Indexes into the previous visible order may be stale.
internal struct TableTreeBindings<State> {
    let get: (State) -> TableState
    let update: (inout State, (inout TableState) -> Void) -> Void
    let count: (State) -> Int
    let id: (State, Int) -> String
    let nesting: (State, Int) -> TableRowNesting
    let select: ((inout State, String, inout Tx) -> Void)?
    let toggle: ((inout State, String, Bool, inout Tx) -> Void)?
    let visuals: TableTreeVisuals

    func row(_ state: State, _ i: Int) -> TableTreeRow<State> {
        let count = self.count, nesting = self.nesting, toggle = self.toggle, id = self.id
        return TableTreeRow(nesting: nesting(state, i), visuals: visuals) { state, tx in
            guard i < count(state), let open = nesting(state, i).expanded, let toggle else {
                tx.liveOnly()
                return
            }
            let key = id(state, i)
            toggle(&state, key, !open, &tx)
        }
    }

    func handleKey(_ state: inout State, _ ev: KeyEvent, _ tx: inout Tx) -> Bool {
        guard ev.key == .arrowLeft || ev.key == .arrowRight else { return false }
        let len = count(state)
        var model = get(state)
        guard len > 0, let cursor = model.cursorRow(len: len, idAt: { id(state, $0) }) else { return false }
        let action = decideTreeGridKey(ev, direction: tx.keyDirection(), keyRepeat: tx.keyRepeat(),
                                       cursorRow: cursor, len: len, nestingAt: { nesting(state, $0) })
        switch action {
        case .ignored:
            return false
        case .consume:
            tx.liveOnly()
        case .toggle(let i, let open):
            if let toggle {
                let key = id(state, i)
                toggle(&state, key, open, &tx)
            } else {
                tx.liveOnly()
            }
        case .move(let target):
            let key = id(state, target)
            update(&state) { $0.reveal(key, rowIndex: target, tx: &tx) }
            select?(&state, key, &tx)
        }
        return true
    }
}
