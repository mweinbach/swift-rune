#if !RuneKitCoreOnly || RuneKitNumberPad
import Rune
import RuneMotion

private let padBackspaceIcon = SVGIcon(
    viewBox: 20,
    body: #"<path d="M7.4 4.5H16.2C17.0 4.5 17.6 5.1 17.6 5.9V14.1C17.6 14.9 17.0 15.5 16.2 15.5H7.4L2.8 10L7.4 4.5Z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/><path d="M10.2 7.8L14.2 12.2M14.2 7.8L10.2 12.2" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/>"#
)

private struct PadMetrics {
    let height: Float
    let radius: Float
    let digit: TextStyle
    let letters: TextStyle
    let action: TextStyle
    let iconSize: Float

    init(_ k: Kit, _ size: ControlSize, height: Float?, radius: Float?) {
        let metrics: (Float, Float, Float, Float, Float) = switch size {
        case .mini: (32, 14, 8, 14, k.radius.sm)
        case .small, .sm: (38, 16, 9, 16, k.radius.md)
        case .regular, .md: (44, 18, 9.5, 18, k.radius.md)
        case .large, .lg: (52, 21, 10, 20, k.radius.lg)
        case .extraLarge: (60, 24, 11, 22, k.radius.lg)
        }
        self.height = height ?? k.textSize(metrics.0)
        self.radius = radius ?? metrics.4
        var digit = k.ty.uiMedium
        digit.size = k.textSize(metrics.1)
        digit.lineHeight = digit.size * 1.15
        digit.weight = 500
        self.digit = digit.features.isEmpty ? digit.features("'tnum' 1") : digit
        var letters = k.ty.smallMedium
        letters.size = k.textSize(metrics.2)
        letters.lineHeight = letters.size * 1.15
        letters.letterSpacing = 0.8
        letters.weight = 500
        self.letters = letters
        action = k.text(k.ty.uiMedium)
        iconSize = k.textSize(metrics.3)
    }
}

/// Empty slots retain geometry. Directional navigation sees only enabled keys.
private struct PadNavigation {
    var rows: [[String?]] = []
    var enabled: Set<PadKey> = []

    func navigate(_ event: KeyEvent, _ tx: inout Tx) -> Bool {
        let mods = event.mods
        guard !mods.cmd, !mods.alt, !mods.logo, !mods.ctrl, let focused = tx.focused() else { return false }
        let dr: Int, dc: Int
        switch event.key {
        case .arrowLeft: (dr, dc) = (0, -1)
        case .arrowRight: (dr, dc) = (0, 1)
        case .arrowUp: (dr, dc) = (-1, 0)
        case .arrowDown: (dr, dc) = (1, 0)
        default: return false
        }
        guard var r = rows.firstIndex(where: { $0.contains(focused) }),
              var c = rows[r].firstIndex(of: focused) else { return false }
        while true {
            r += dr
            c += dc
            guard rows.indices.contains(r) else { return false }
            let row = rows[r]
            let target: String?
            if dr == 0 {
                guard row.indices.contains(c) else { return false }
                target = row[c]
            } else {
                guard !row.isEmpty else { continue }
                target = row[min(c, row.count - 1)] ?? row.compactMap { $0 }.first
            }
            if let target {
                tx.focus(target, ring: true)
                return true
            }
        }
    }
}

public extension NumberPad {
    func build(_ k: Kit) -> El<State> {
        let metrics = PadMetrics(k, controlSize, height: height, radius: cornerRadius)
        let dispatch = input.dispatch
        let (main, extra) = resolvedRows()
        var navigation = PadNavigation()
        func grid(_ cells: [PadKey?], _ columns: Int, _ suffix: String, isExtra: Bool) -> El<State> {
            var container: El<State> = el().key("\(prefix)-\(suffix)").wFull()
                .gridColumns(Array(repeating: .new(0, 1), count: columns)).gaps(spacing, spacing)
            for (index, cell) in cells.enumerated() {
                if index % columns == 0 { navigation.rows.append([]) }
                var target: String?
                if let key = cell {
                    let keyID = "\(prefix)-\(key.keySuffix)"
                    let state = resolvedState(key)
                    if state != .disabled {
                        navigation.enabled.insert(key)
                        target = keyID
                    }
                    container = container.child(button(k, key, keyID, state, isExtra, metrics, dispatch))
                } else {
                    container = container.child(el().h(metrics.height).a11yHidden())
                }
                navigation.rows[navigation.rows.count - 1].append(target)
            }
            return container
        }
        var root: El<State> = col().key(prefix).wFull().gap(spacing).dir(.ltr)
            .role(.group).roleDescriptionStatic("keypad").label(padLabel ?? "Number pad")
            .child(grid(main, 3, "grid", isExtra: false))
        if !extra.isEmpty {
            root = root.child(grid(extra, extra.count, "extra", isExtra: true))
        }
        if visualState == .disabled { return root.disabled(true) }
        let separator = input.config.effectiveSeparator
        return root.onKey { [navigation, keysFocusable] state, event, tx in
            if keysFocusable && navigation.navigate(event, &tx) { return true }
            guard let key = keyEventToPadKey(event, decimalSeparator: separator),
                  navigation.enabled.contains(key) else { return false }
            // Return activates the focused button before considering a submit.
            if key == .action && keysFocusable && tx.focused() != nil { return false }
            dispatch(&state, key, &tx)
            return true
        }
    }
}

private extension NumberPad {
    func resolvedRows() -> (main: [PadKey?], extra: [PadKey?]) {
        var utilities: [PadKey] = []
        if input.config.allowDecimal { utilities.append(.decimal) }
        if input.config.allowNegative { utilities.append(.sign) }
        if showClear { utilities.append(.clear) }
        var left: PadKey?
        var right: PadKey? = showBackspace ? .backspace : nil
        switch actionSpec?.placement {
        case .bottomLeft: left = .action
        case .bottomRight:
            left = right ?? (utilities.isEmpty ? nil : utilities.removeFirst())
            right = .action
        case .auto where utilities.isEmpty: left = .action
        case .auto, .bottomRow, .none:
            if !utilities.isEmpty { left = utilities.removeFirst() }
            if actionSpec != nil { utilities.append(.action) }
        }
        var cells: [PadKey?] = (UInt8(1)...9).map { .digit($0) }
        cells += [left, .digit(0), right]
        return (cells, utilities)
    }

    func resolvedState(_ key: PadKey) -> ControlVisualState {
        if visualState == .disabled { return .disabled }
        if let digit = key.asDigit, disabledMask[Int(digit)] { return .disabled }
        if isDisabled?(key) == true { return .disabled }
        return states[key] ?? visualState
    }

    func skin(_ k: Kit, _ key: PadKey, _ highContrast: Bool, _ extra: Bool) -> ButtonSkin {
        let c = k.c
        if key == .action {
            let variant = actionSpec?.variant ?? (extra ? .submit : .neutral)
            var skin = ButtonSkin.forVariant(k, variant)
            if highContrast && skin.fill.a < 0.99 { skin.fill = c.bgButtonNeutral }
            return skin
        }
        let ink = highContrast ? c.textStrong : c.textBase
        if padAppearance == .plain && (key.asDigit != nil || highContrast) {
            var skin = ButtonSkin.forVariant(k, .neutral)
            skin.ink = ink
            skin.disabledOpacity = 0.45
            if highContrast {
                skin.fill = c.bgButtonNeutral
                skin.shadows = []
            }
            return skin
        }
        let minimal = padAppearance == .minimal
        return ButtonSkin(
            fill: highContrast ? c.bgButtonNeutral : (minimal ? .transparent : c.layer02),
            hover: c.hover, pressed: c.pressed, ink: ink, icon: ink,
            ring: highContrast || minimal ? nil : (0.5, c.borderMuted),
            disabledOpacity: minimal ? 0.4 : 0.45
        )
    }

    func accessibleLabel(_ key: PadKey) -> String {
        if let label = labels[key] { return label }
        if key == .decimal && input.config.effectiveSeparator != "." { return "Decimal separator" }
        if key == .action, let actionSpec { return actionSpec.label }
        return key.defaultLabel
    }

    func button(
        _ k: Kit, _ key: PadKey, _ keyID: String, _ state: ControlVisualState, _ extra: Bool,
        _ metrics: PadMetrics, _ dispatch: @escaping (inout State, PadKey, inout Tx) -> Void
    ) -> El<State> {
        let enabled = state != .disabled
        let highContrast = k.isIncreasedContrast() || k.forced != nil
        let skin = skin(k, key, highContrast, extra)
        let subInk = highContrast ? k.c.textBase : k.c.textMuted
        var button: El<State> = col().key(keyID).wFull().h(metrics.height).center().rounded(metrics.radius)
        button = skin.paint(k, button, state, interactive: enabled).focusable(keysFocusable && enabled)
        if highContrast { button = button.border(1, k.forced == nil ? k.c.borderStrong : k.c.textBase) }
        button = button.child(content(key, skin.ink, subInk, metrics))
        if scaleOnPress.isFinite && scaleOnPress > 0 && scaleOnPress != 1 {
            if state == .pressed {
                button = button.scale(scaleOnPress)
            } else if state == .rest {
                button = button.pressScale(scaleOnPress)
                    .pressMotion(.tween(duration: 0.15, easing: .easeOut), .spring(Spring(duration: 0.18)))
            }
        }
        button = k.disabledDimAlpha(button, !enabled, alpha: skin.disabledOpacity)
            .role(.button).label(accessibleLabel(key)).disabled(!enabled).preserveFocusOnPress()
        guard enabled else { return button }
        button = button.cursor(.pointer)
        if keysFocusable { button = button.pressOnReturn() }
        if key == .backspace, hold.mode != .off, let holdLens {
            button = button.onDrag { [hold] state, drag, tx in
                holdLens.update(&state) { pad in
                    let p = drag.local
                    let inside = p.x >= 0 && p.y >= 0 && p.x <= drag.size.x && p.y <= drag.size.y
                    switch drag.phase {
                    case .down: pad.beginBackspaceTx(hold, &tx)
                    case .move: if !inside { pad.cancel() }
                    case .up:
                        if drag.isCancelled || !inside { pad.cancel() }
                        else { pad.endBackspace() }
                    }
                }
                tx.liveOnly()
            }
            return button.onPress { state, tx in
                if holdLens.update(&state, { $0.takeSuppressPress() }) { tx.liveOnly(); return }
                dispatch(&state, key, &tx)
            }
        }
        return button.onPress { state, tx in dispatch(&state, key, &tx) }
    }

    func content(_ key: PadKey, _ ink: Color, _ subInk: Color, _ metrics: PadMetrics) -> El<State> {
        func label(_ value: String, _ style: TextStyle, _ color: Color) -> El<State> {
            text(value).font(style).color(color).unselectable().a11yHidden()
        }
        switch key {
        case .digit:
            let digit = label(key.digitStr ?? "", metrics.digit, ink)
            guard showLetters, let letters = key.letters else { return digit }
            return col().center().gap(1).a11yHidden().child(digit).child(label(letters, metrics.letters, subInk))
        case .decimal: return label(input.config.effectiveSeparator, metrics.digit, ink)
        case .sign: return label("−", metrics.digit, ink)
        case .backspace: return icon(padBackspaceIcon, size: metrics.iconSize).color(ink).a11yHidden()
        case .clear: return label("C", metrics.action, ink)
        case .action:
            var action: El<State> = row().center().gap(6).a11yHidden()
            if let spec = actionSpec {
                if let image = spec.icon {
                    action = action.child(icon(image, size: metrics.iconSize * 0.85).color(ink).a11yHidden())
                }
                action = action.child(label(spec.label, metrics.action, ink))
            }
            return action
        }
    }
}
#endif
