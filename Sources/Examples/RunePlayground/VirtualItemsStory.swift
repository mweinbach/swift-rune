import Foundation
import Rune

private let virtualGridCols: Int = 50
private let virtualGridRows: Int = 50 // 2,500 positioned canvas nodes
private let virtualCellW: Float = 148.0
private let virtualCellH: Float = 84.0
private let virtualViewW: Float = 520.0
private let virtualViewH: Float = 280.0

public final class CanvasItems: VirtualItems, @unchecked Sendable {
    public typealias State = VirtualItemsDemo

    private let lock = NSLock()
    private var _ver: UInt64 = 1
    private var _camX: Float = 0.0
    private var _camY: Float = 0.0
    private var _scale: Float = 1.0
    private var _budget: Int? = 12
    private var _dark: Bool = true
    private var _visible: [Int] = []
    public let stats: LiveText

    public init() {
        self.stats = LiveText("")
        recompute()
    }

    public var camX: Float {
        get { lock.withLock { _camX } }
        set { lock.withLock { _camX = newValue } }
    }

    public var camY: Float {
        get { lock.withLock { _camY } }
        set { lock.withLock { _camY = newValue } }
    }

    public var scale: Float {
        get { lock.withLock { _scale } }
        set { lock.withLock { _scale = newValue } }
    }

    public var budget: Int? {
        get { lock.withLock { _budget } }
        set { lock.withLock { _budget = newValue } }
    }

    public var dark: Bool {
        get { lock.withLock { _dark } }
        set { lock.withLock { _dark = newValue } }
    }

    public func version() -> UInt64 {
        lock.withLock { _ver }
    }

    public func mountBudget() -> Int? {
        lock.withLock { _budget }
    }

    public func keys() -> [String] {
        lock.withLock { _visible.map { "node-\($0)" } }
    }

    public func centerWorld() -> (Float, Float) {
        lock.withLock {
            let s = max(0.25, _scale)
            return ((-_camX + virtualViewW * 0.5) / s, (-_camY + virtualViewH * 0.5) / s)
        }
    }

    public func mountPriority(for key: String) -> Float {
        let idx = Int(key.replacingOccurrences(of: "node-", with: "")) ?? 0
        let x = Float(idx % virtualGridCols) * virtualCellW + virtualCellW * 0.5
        let y = Float(idx / virtualGridCols) * virtualCellH + virtualCellH * 0.5
        let (cx, cy) = centerWorld()
        let dx = x - cx
        let dy = y - cy
        return dx * dx + dy * dy
    }

    public func recompute() {
        let statsLine: String? = lock.withLock {
            let s = max(0.25, _scale)
            let left = (-_camX) / s - virtualCellW
            let top = (-_camY) / s - virtualCellH
            let right = left + virtualViewW / s + virtualCellW * 2.0
            let bottom = top + virtualViewH / s + virtualCellH * 2.0

            let c0 = Int(max(0.0, floorf(left / virtualCellW)))
            let c1 = min(virtualGridCols, Int(max(0.0, ceilf(right / virtualCellW))))
            let r0 = Int(max(0.0, floorf(top / virtualCellH)))
            let r1 = min(virtualGridRows, Int(max(0.0, ceilf(bottom / virtualCellH))))

            var next: [Int] = []
            if r0 < r1 && c0 < c1 {
                next.reserveCapacity((r1 - r0) * (c1 - c0))
                for r in r0..<r1 {
                    for c in c0..<c1 {
                        next.append(r * virtualGridCols + c)
                    }
                }
            }
            guard _visible != next else { return nil }
            let count = next.count
            _visible = next
            _ver &+= 1
            let budgetLabel = _budget.map { "\($0)/frame" } ?? "all"
            return String(
                format: "2,500 nodes · %d in window · budget %@ · cam (%.0f, %.0f) @ %.0f%%",
                count, budgetLabel, -_camX, -_camY, s * 100.0
            )
        }
        if let statsLine {
            stats.set(statsLine)
        }
    }

    // MARK: - VirtualItems Protocol

    public var count: Int {
        lock.withLock { _visible.count }
    }

    public func key(at index: Int) -> String {
        lock.withLock {
            guard _visible.indices.contains(index) else { return "node-0" }
            return "node-\(_visible[index])"
        }
    }

    public func estimatedHeight(at index: Int) -> Float {
        virtualCellH
    }

    public func build(at index: Int) -> El<VirtualItemsDemo> {
        let (idx, isDark) = lock.withLock { () -> (Int, Bool) in
            let id = _visible.indices.contains(index) ? _visible[index] : 0
            return (id, _dark)
        }
        let c = idx % virtualGridCols
        let r = idx / virtualGridCols
        let t = Tok.theme(dark: isDark)
        let accent = Tok.accent(idx % 6, dark: isDark)
        return col()
            .key("node-\(idx)")
            .size(virtualCellW - 14.0, virtualCellH - 14.0)
            .absolute(x: Float(c) * virtualCellW + 7.0, y: Float(r) * virtualCellH + 7.0)
            .p(8)
            .gap(4)
            .rounded(Tok.Radius.sm)
            .bg(t.card)
            .border(1, t.cardBorder)
            .focusBorder(accent)
            .focusable(true)
            .role(.button)
            .label("Node \(r),\(c)")
            .child(
                row()
                    .wFull()
                    .justifyBetween()
                    .centerY()
                    .child(text(String(format: "Node #%04d", idx)).font(Tok.Typography.label).color(t.text))
                    .child(el().size(8, 8).rounded(4).bg(accent))
            )
            .child(text("grid (\(c), \(r))").font(Tok.Typography.label).color(t.textSecondary))
    }
}

public struct VirtualItemsDemo: Sendable {
    public var camOffset: Live<Vec2>
    public var camScale: Live<Float>
    public var dragStart: Vec2
    public var items: CanvasItems

    public init() {
        self.camOffset = Live<Vec2>(.zero)
        self.camScale = Live<Float>(1.0)
        self.dragStart = .zero
        self.items = CanvasItems()
    }

    public mutating func panTo(_ x: Float, _ y: Float) {
        items.camX = x
        items.camY = y
        camOffset.set(Vec2(x, y))
        items.recompute()
    }

    public mutating func setZoom(_ z: Float) {
        items.scale = z
        camScale.set(z)
        items.recompute()
    }
}

public func virtualItemsStory() -> Story<VirtualItemsDemo> {
    Story(path: "Lists/Virtual items canvas", { VirtualItemsDemo() }, virtualItemsView)
        .trigger("p", "Pan +300,+160") { s, play in
            play.tx.liveOnly()
            let x = s.items.camX - 300.0
            let y = s.items.camY - 160.0
            s.panTo(x, y)
        }
        .trigger("r", "Reset camera") { s, play in
            play.tx.liveOnly()
            s.setZoom(1.0)
            s.panTo(0.0, 0.0)
        }
        .variant("Default (budget 12)") { _, _ in }
        .variant("Panned mid-grid") { s, _ in
            s.panTo(-1800.0, -960.0)
        }
        .variant("Zoomed out 60%") { s, _ in
            s.setZoom(0.6)
            s.panTo(-900.0, -480.0)
        }
}

public func virtualItemsView(_ s: VirtualItemsDemo, _ cx: inout Cx<VirtualItemsDemo>) -> El<VirtualItemsDemo> {
    let dark = cx.systemDark
    s.items.dark = dark
    let t = Tok.theme(dark: dark)
    let accent = Tok.accent(0, dark: dark)

    func btn(_ key: String, _ label: String, _ f: @escaping (inout VirtualItemsDemo, inout Tx) -> Void) -> El<VirtualItemsDemo> {
        row()
            .key(key)
            .h(26)
            .px(10)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(t.controlTrack)
            .hover(t.hover)
            .focusable(true)
            .role(.button)
            .label(label)
            .onPress(f)
            .child(text(label).font(Tok.Typography.label).color(t.text))
    }

    let stage: El<VirtualItemsDemo> = el()
        .key("viewport")
        .size(virtualViewW, virtualViewH)
        .rounded(Tok.Radius.md)
        .bg(t.bg)
        .border(1, t.cardBorder)
        .clipSoft(0.0)
        .onDrag { state, d, tx in
            tx.liveOnly()
            if d.phase == .down {
                state.dragStart = Vec2(state.items.camX, state.items.camY)
            }
            state.panTo(state.dragStart.x + d.delta.x, state.dragStart.y + d.delta.y)
        }
        .child(
            el()
                .key("canvas")
                .wFull()
                .hFull()
                .liveOffset(s.camOffset.binding)
                .liveScale(s.camScale.binding)
                .virtualItems(s.items)
        )

    return col()
        .wFull()
        .hFull()
        .center()
        .p(16)
        .gap(10)
        .child(
            row()
                .w(virtualViewW)
                .gap(8)
                .centerY()
                .child(btn("pan-right", "Pan →") { state, tx in
                    tx.liveOnly()
                    let (x, y) = (state.items.camX - 320.0, state.items.camY)
                    state.panTo(x, y)
                })
                .child(btn("pan-down", "Pan ↓") { state, tx in
                    tx.liveOnly()
                    let (x, y) = (state.items.camX, state.items.camY - 180.0)
                    state.panTo(x, y)
                })
                .child(btn("zoom-toggle", "Toggle 60%/100%") { state, tx in
                    tx.liveOnly()
                    let next: Float = state.items.scale < 0.8 ? 1.0 : 0.6
                    state.setZoom(next)
                })
                .child(btn("reset", "Reset") { state, tx in
                    tx.liveOnly()
                    state.setZoom(1.0)
                    state.panTo(0.0, 0.0)
                })
        )
        .child(stage)
        .child(
            row()
                .w(virtualViewW)
                .justifyBetween()
                .centerY()
                .child(liveText(s.items.stats).font(Tok.Typography.label).color(accent))
                .child(text("Drag canvas to pan · Tab focuses & pins a node").font(Tok.Typography.label).color(t.textSecondary))
        )
}
