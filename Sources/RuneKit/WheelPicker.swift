#if !RuneKitCoreOnly || RuneKitWheelPicker
import Rune

/// A vertical option picker with optional looping, per-row rendering and
/// spring settling. Use a model binding for continuous drag and type-ahead.
public struct WheelPicker<State, Value: Equatable>: WheelControl {
    public var wheelStyle = WheelStyle()
    let snapshot: WheelPickerState
    let items: [WheelOption<Value>]
    var prefix: String?
    var current: Value?
    var lens: Headless.Lens<WheelPickerState>?
    var change: ((inout State, Value, inout Tx) -> Void)?
    var liveChange: ((inout State, Value) -> Void)?
    var horizontalKey: ((Int, inout Tx) -> Bool)?
    var loops = false
    private var fixedWidth: Float?
    private var minimumOpacity: Float = 0.5
    private var minimumScale: Float = 0.85
    private var style: TextStyle?
    private var tabular = false
    private var accessibleLabel: String?
    private var accessibleDescription: String?
    private var renderer: ((WheelOption<Value>, RowLook) -> El<State>)?

    public init(
        _ state: WheelPickerState, _ items: [WheelOption<Value>],
        _ path: WritableKeyPath<State, WheelPickerState>? = nil
    ) {
        snapshot = state
        self.items = items
        lens = path.map(Headless.Lens.init)
    }

    private func with(_ modify: (inout Self) -> Void) -> Self {
        var copy = self
        modify(&copy)
        return copy
    }

    public func key(_ key: String) -> Self { with { $0.prefix = kitNonblank(key) } }
    public func value(_ value: Value?) -> Self { with { $0.current = value } }
    public func onEdit(_ path: WritableKeyPath<State, WheelPickerState>) -> Self { with { $0.lens = .init(path) } }
    public func onEdit(lens: Headless.Lens<WheelPickerState>) -> Self { with { $0.lens = lens } }
    public func onChange(_ action: @escaping (inout State, Value) -> Void) -> Self {
        onChangeTx { app, value, _ in action(&app, value) }
    }
    public func onChangeTx(_ action: @escaping (inout State, Value, inout Tx) -> Void) -> Self {
        with { $0.change = action }
    }
    public func onLiveChange(_ action: @escaping (inout State, Value) -> Void) -> Self {
        with { $0.liveChange = action }
    }
    public func width(_ width: Float) -> Self {
        with { if width.isFinite && width > 0 { $0.fixedWidth = width } }
    }
    public func looping(_ enabled: Bool = true) -> Self { with { $0.loops = enabled } }
    public func minOpacity(_ opacity: Float) -> Self {
        with { if opacity.isFinite { $0.minimumOpacity = min(1, max(0, opacity)) } }
    }
    public func minScale(_ scale: Float) -> Self {
        with { if scale.isFinite { $0.minimumScale = min(1, max(0.5, scale)) } }
    }
    public func textStyle(_ style: TextStyle) -> Self { with { $0.style = style } }
    public func tabularNums(_ enabled: Bool = true) -> Self { with { $0.tabular = enabled } }
    public func label(_ label: String) -> Self { with { $0.accessibleLabel = kitNonblank(label) } }
    public func description(_ description: String) -> Self { with { $0.accessibleDescription = kitNonblank(description) } }
    public func renderItem(_ render: @escaping (WheelOption<Value>, RowLook) -> El<State>) -> Self {
        with { $0.renderer = render }
    }

    /// External values control an idle, integral wheel. A mid-row drag or a
    /// spring uses its own continuous position even if a change callback has
    /// already published the destination.
    func resolveSelection(_ controlled: Int?) -> (Int?, Double) {
        guard !items.isEmpty else { return (nil, 0) }
        let raw = snapshot.offset
        func nearest(_ offset: Double) -> Int? {
            snapNearestIndex(offset, len: items.count, looping: loops) { items[$0].disabled }
        }
        if snapshot.phase != .idle || (snapshot.isInitialized && abs(raw - raw.rounded()) > 1e-4) {
            return (nearest(raw), raw)
        }
        if let controlled, !snapshot.isInitialized || snapshot.selectedIndex != controlled {
            return (controlled, Double(controlled))
        }
        if snapshot.isInitialized {
            let offset = applyWheelBounds(raw, len: items.count, looping: loops, rubberBand: false)
            let valid = snapshot.selectedIndex.flatMap { items.indices.contains($0) && !items[$0].disabled ? $0 : nil }
            return (valid ?? nearest(offset), offset)
        }
        let first = items.firstIndex { !$0.disabled }
        return (first, Double(first ?? 0))
    }

    private func band(_ k: Kit, fill: Color, radius: Float, top: Float) -> El<State> {
        let spec = wheelStyle.indicator
        let contrast = k.isIncreasedContrast()
        let border = k.forced ?? spec.border ?? (contrast ? k.c.borderStrong : k.c.borderMuted)
        let thickness = k.forced != nil ? 2 : contrast ? max(1.5, spec.borderWidth) : spec.borderWidth
        var band: El<State> = el().pin(top: top, right: spec.insetX, left: spec.insetX)
            .h(wheelStyle.itemHeight).rounded(radius).bg(fill).a11yHidden()
        if thickness > 0 { band = band.border(thickness, border) }
        if spec.backdropBlur > 0 && k.forced == nil { band = band.backdropBlur(spec.backdropBlur) }
        return band
    }

    private func font(_ fallback: TextStyle) -> TextStyle {
        let font = style ?? fallback
        return tabular && font.features.isEmpty ? font.features("'tnum' 1") : font
    }

    private func rows(
        _ k: Kit, _ handlers: WheelPickerHandlers<State, Value>, fill: Color, height: Float
    ) -> (rows: [El<State>], active: String?) {
        guard !items.isEmpty else { return ([], nil) }
        let contrast = k.isIncreasedContrast()
        let forced = k.forced != nil
        let ink = forced ? k.c.textBase : legible(k.c.textAccent, kitOver(fill, k.c.bgBase), min: contrast ? 7 : 4.5)
        let normal = font(k.ty.body)
        let selected = font(k.ty.bodyMedium)
        let half = wheelStyle.visibleCount / 2
        let overscan = half + 1
        let itemHeight = wheelStyle.itemHeight
        let interactive = wheelStyle.visualState != .disabled
        let position = handlers.offset
        let base = position.rounded(.down)
        var rows: [El<State>] = []
        rows.reserveCapacity(2 * overscan + 1)
        var active: String?
        for slot in -overscan...overscan {
            let virtual = base + Double(slot)
            let index = handlers.looping ? wrapOffset(virtual, len: items.count) : virtual
            guard let i = Int(exactly: index), items.indices.contains(i) else { continue }
            let item = items[i]
            let distance = Float(virtual - position)
            let centered = handlers.selected == i && abs(distance) < 0.5
            let (look, y) = computeRowLook(
                distance: distance, halfVisible: half, selected: centered, disabled: item.disabled,
                minOpacity: minimumOpacity, minScale: minimumScale, tilt: wheelStyle.tilt,
                highContrast: contrast, forcedColors: forced
            )
            let rowHeight = max(1, itemHeight * look.verticalScale)
            let top = height * 0.5 + y * itemHeight - rowHeight * 0.5
            let content: El<State>
            if let renderer {
                content = renderer(item, look)
            } else {
                let color = item.disabled ? k.c.textFaint : centered ? ink : k.c.textMuted
                content = text(item.label).font(centered ? selected : normal).color(color)
                    .singleLine().truncate().unselectable().a11yHidden()
            }
            // The picker drives continuous offsets. A second layout spring here would
            // move hit regions out of sync during fast key presses and wheel ticks.
            var row: El<State> = el().pin(top: top, right: 0, left: 0).h(rowHeight).px(8)
                .instantChanges().center().scale(look.scale).layerOpacity(look.opacity).child(content)
            if let prefix {
                let suffix = handlers.looping ? "-s\(slot + overscan)" : ""
                let key = "\(prefix)-row-\(i)" + suffix
                if centered && active == nil { active = key }
                row = row.key(key)
            }
            switch wheelStyle.role {
            case .spinButton: row = row.a11yHidden()
            case .listBox: row = row.role(.option).label(item.label).checked(centered).ariaDisabled(item.disabled)
            }
            if interactive && !item.disabled {
                row = row.cursor(.pointer).onPress { app, tx in handlers.press(i, &app, &tx) }
            }
            rows.append(row)
        }
        return (rows, active)
    }

    public func build(_ k: Kit) -> El<State> {
        let handlers = WheelPickerHandlers(self)
        let visible = wheelStyle.visibleCount
        let height = wheelStyle.itemHeight * Float(visible)
        let bandTop = wheelStyle.itemHeight * Float(visible / 2)
        let radius = wheelStyle.indicator.radius ?? k.radius.md
        let fill = k.forced != nil ? k.c.bgBase : wheelStyle.indicator.fill ?? k.c.layer02
        let (rows, active) = rows(k, handlers, fill: fill, height: height)
        var viewport: El<State> = el().wFull().h(height)
            .child(band(k, fill: fill, radius: radius, top: bandTop)).children(rows)
        let factor: Float = k.isIncreasedContrast() ? 0.45 : 0.9
        let fade = wheelStyle.fade && visible >= 3 && k.forced == nil ? min(bandTop * factor, height * 0.45) : 0
        if let surface = wheelStyle.fadeSurface, fade > 0 {
            let clear = surface.alpha(0)
            viewport = viewport.clipSoft(0)
                .child(el().pin(top: 0, right: 0, left: 0).h(fade).gradient(surface, clear).a11yHidden().inert())
                .child(el().pin(right: 0, bottom: 0, left: 0).h(fade).gradient(clear, surface).a11yHidden().inert())
        } else if fade > 0 {
            viewport = viewport.clipFadeLinear(top: fade, bottom: fade)
        } else {
            viewport = viewport.clipSoft(0)
        }
        var root: El<State> = el().h(height).rounded(radius).child(viewport)
        if let fixedWidth { root = root.w(fixedWidth) }
        else { root = root.minW(k.textSize(64)).grow() }
        if let prefix { root = root.key(prefix) }
        root = root.label(accessibleLabel ?? "Picker").orientation(.vertical)
            .a11yValue(handlers.selected.map { items[$0].label } ?? "")
        if let accessibleDescription { root = root.description(accessibleDescription) }
        switch wheelStyle.role {
        case .spinButton:
            root = root.role(.spinbutton)
            if !items.isEmpty {
                root = root.rangeValue(Double(handlers.selected ?? 0), min: 0, max: Double(items.count - 1))
                    .rangeStep(Double(1))
            }
        case .listBox:
            root = root.role(.listbox)
            if let active { root = root.activeDescendant(active) }
        }
        let forceFocus = wheelStyle.visualState == .focus
        if let highlight = k.forced {
            root = root.focusRing(2, 2, highlight)
            if forceFocus { root = root.outline(width: 2, offset: 2, color: highlight) }
        } else {
            root = k.focusRingState(root, 2, 2, forceFocus)
        }
        if wheelStyle.visualState == .disabled { return k.disabledDim(root.disabled(true), true) }
        guard !items.isEmpty else { return root }
        root = root.focusable().cursor(snapshot.isDragging ? .grabbing : .grab).claimsDragAxis(false)
        return handlers.attach(to: root)
    }
}
#endif
