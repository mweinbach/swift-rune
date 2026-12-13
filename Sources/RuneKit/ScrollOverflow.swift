import Rune
import RuneMotion

/// Window-scoped references retained across rebuilds. Drop old unmounted paths
/// first so churn in an unrelated list does not reset the visible strips.
struct OverflowViews<View: AnyObject> {
    private var entries: [String: View] = [:]

    static func kept(_ path: String, limit: Int = 128, make: () -> View) -> View {
        runtimeSlot(Self.init).withValue { cache in
            if let view = cache.entries[path] { return view }
            if cache.entries.count >= limit {
                for old in Array(cache.entries.keys) {
                    if isKnownUniquelyReferenced(&cache.entries[old]) {
                        cache.entries.removeValue(forKey: old)
                    }
                }
                if cache.entries.count >= limit { cache.entries.removeAll(keepingCapacity: true) }
            }
            let view = make()
            cache.entries[path] = view
            return view
        }
    }
}

/// Overlays fading page buttons only on edges with hidden horizontal content.
/// The page target is retained while a scroll animates, so rapid presses add up.
public struct ScrollOverflow<State> {
    private let key: String
    private let viewport: El<State>
    private var fillColor: Color?

    public init(_ key: String, _ viewport: El<State>) {
        self.key = key
        self.viewport = viewport
    }

    public func fill(_ color: Color) -> Self {
        var result = self
        result.fillColor = color
        return result
    }

    public func build(_ kit: Kit) -> El<State> {
        let look = OverflowLook(kit, fill: fillColor)
        let key = self.key
        let content = viewport.key(key).shrink(1).minW(0).bindPath { path, bind in
            let area = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
            let edges = OverflowViews.kept(area, make: OverflowEdges.init)
            bind.onScrollOffset(edges.follow)
        }
        return row().key("\(key)-overflow").itemsStretch().child(content).bindPath { path, bind in
            let edges = OverflowViews.kept(path, make: OverflowEdges.init)
            let target = "\(path)/@\(key)"
            bind.child(look.chevron(edges, end: false, target: target))
            bind.child(look.chevron(edges, end: true, target: target))
        }
    }
}

final class OverflowEdges {
    private var position = ScrollPos()
    private var aim: Float?
    let start = Live<Float>(0)
    let end = Live<Float>(0)

    func follow(_ pos: ScrollPos) {
        // A fresh observer can receive the current position again after
        // a rebuild, including debug validation of a live-only press. That
        // replay is not a user interruption of the in-flight page.
        let replay = pos.source == .none && pos.offset64 == position.offset64
            && pos.viewport == position.viewport && pos.max64 == position.max64
        position = pos
        if !replay && (pos.source != .programmatic || aim.map({ abs(pos.offset.x - $0) <= 0.5 }) == true) {
            aim = nil
        }
        let limit = max(0, pos.max.x)
        let offset = max(0, min(limit, pos.offset.x))
        start.set(offset > 1 ? 1 : 0)
        end.set(limit - offset > 1 ? 1 : 0)
    }

    func page(end: Bool, width: Float, target: String, tx: inout Tx) {
        let viewport = position.viewport.x
        let step = max(viewport - 2 * width, viewport * 0.5)
        let from = aim ?? position.offset.x
        let to = max(0, min(position.max.x, from + (end ? step : -step)))
        tx.liveOnly()
        if abs(to - position.offset.x) <= 0.01 && aim == nil { return }
        aim = to
        tx.scrollTo(target, x: to, y: position.offset.y)
    }
}

struct OverflowLook {
    let fill: Color
    let border: Color
    let ink: Color
    let hover: Color
    let solid: Bool
    let width: Float
    let glyph: Float
    let arrow: SVGIcon

    init(_ kit: Kit, fill: Color?) {
        solid = kit.isIncreasedContrast() || kit.forced != nil
        self.fill = fill ?? kit.c.bgBase
        border = kit.c.borderStrong
        ink = solid ? kit.c.textStrong : kit.c.iconBase
        hover = kit.c.textStrong
        width = kit.textSize(28)
        glyph = kit.textSize(16)
        arrow = kit.glyph.chevronDown
    }

    func chevron<State>(_ edges: OverflowEdges, end: Bool, target: String) -> El<State> {
        let opacity = end ? edges.end : edges.start
        let angle: Float = end ? -.pi / 2 : .pi / 2
        var background: El<State> = el()
            .key(end ? "overflow-end" : "overflow-start")
            .pin(top: 0, right: end ? 0 : nil, bottom: 0, left: end ? nil : 0)
            .w(width).center().hoverGroup().a11yHidden()
            .liveOpacity(opacity.smoothWith(Curve.spring(Spring(duration: 0.15, bounce: 0))))
        if solid {
            background = background.bg(fill).borderSides(right: end ? 0 : 1, left: end ? 1 : 0, color: border)
        } else {
            background = background.linearGradient(angle: angle, stops: [
                GradientStop(color: fill, offset: 0),
                GradientStop(color: fill, offset: 0.6),
                GradientStop(color: fill.alpha(0), offset: 1)
            ])
        }
        let mark: El<State> = Rune.icon(arrow, size: glyph).rotate(angle).mirrorInRtl().color(ink).groupColor(hover)
        return background.child(mark).onPress { [width] _, tx in
            edges.page(end: end, width: width, target: target, tx: &tx)
        }.focusable(false)
    }
}
