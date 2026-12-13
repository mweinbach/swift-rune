import Foundation
import Rune

extension PanelView {
    func ghost(_ key: String, _ label: String, accessibility: String, help: String,
               active: Bool? = nil, color: Color? = nil, action: PerfAction) -> Element {
        let selected = active == true
        let ink = selected ? color ?? theme.textChrome : theme.textMuted
        var button = row().key(key).role(.button).label(accessibility).help(help)
        if let active { button = button.checked(active) }
        button = button.focusable(true).pressOnReturn().focusRing(1.5, 1, theme.focusRing)
            .h(18).px(4).rounded(3).itemsCenter().hover(theme.surfaceHover).press(theme.surfacePress)
            .hoverMotion(MotionTokens.INSTANT, MotionTokens.INSTANT_EXIT).shrink(0)
            .onPress { [onAction] state, tx in onAction(&state, action, &tx) }
        return button.child(ltr(label, selected ? PanelType.metaMed : PanelType.meta, ink).opacity(selected ? 0.98 : 0.82))
    }

    private func icon(_ key: String, accessibility: String, help: String, size: Float, radius: Float,
                      disabled: Bool = false, glyph: Element, action: PerfAction) -> Element {
        var button = row().key(key).role(.button).label(accessibility).help(help)
            .size(size, size).rounded(radius).center().shrink(0)
            .disabled(disabled).focusable(!disabled).focusRing(1.5, 1, theme.focusRing)
        if disabled {
            button = button.opacity(0.4)
        } else {
            button = button.pressOnReturn().hover(theme.surfaceHover).press(theme.surfacePress)
                .hoverMotion(MotionTokens.INSTANT, MotionTokens.INSTANT_EXIT)
                .onPress { [onAction] state, tx in onAction(&state, action, &tx) }
        }
        return button.child(glyph)
    }

    private var freezeStrings: (label: String, help: String, action: PerfAction) {
        if window.capture == .frozen {
            return ("Resume live capture", "Resume live capture", .control(.resume))
        }
        return ("Freeze capture", "Pause live capture", .control(.freeze))
    }

    func freezeIcon(_ key: String, size: Float, iconSize: Float) -> Element {
        let frozen = window.capture == .frozen
        let (label, help, action) = freezeStrings
        let shape = frozen ? playGlyph(iconSize, theme.textChrome) : pauseGlyph(iconSize, theme.iconWeak)
        let glyph = el().size(iconSize, iconSize).shape(shape)
        return icon(key, accessibility: label, help: help, size: size, radius: 4, glyph: glyph, action: action)
            .checked(frozen)
    }

    func exportIcon(_ key: String, size: Float, iconSize: Float) -> Element {
        let help = exportBusy ? "Exporting performance trace…" :
            window.hasFrames ? "Export JSON performance trace" : "No frame samples captured yet"
        let glyph = el().size(iconSize, iconSize).shape(downloadGlyph(iconSize, theme.iconWeak))
        return icon(key, accessibility: "Export performance trace", help: help, size: size,
                    radius: 4, disabled: exportBusy || !window.hasFrames,
                    glyph: glyph, action: .exportTrace)
    }

    var bottomDockWidth: Float { dockWidth(full: !layout.isCompact, size: 20) }
    var rightFullDockWidth: Float { dockWidth(full: true, size: 18) }

    private func dockWidth(full: Bool, size: Float) -> Float {
        let n = 2 + (full ? 1 : 0) + (exportEnabled ? 1 : 0) + (forcedCompact ? 0 : 1)
        return Float(n) * size + Float(n - 1) * 2
    }

    func bottomControls(top: Float) -> Element {
        pinnedControls("perf-bottom", top: top, right: 10, size: 20, iconSize: 12.5)
    }

    func rightControls() -> Element {
        pinnedControls("perf-right", top: 6, right: 7, size: 18, iconSize: 12)
    }

    func dockIcon(_ key: String, target: PerfLayout, size: Float, iconSize: Float) -> Element {
        let label = target.isRight ? "Dock performance monitor right" : "Dock performance monitor bottom"
        let help = target.isRight ? "Dock to right sidebar" : "Dock to bottom edge"
        let glyph = el().size(iconSize, iconSize).shape(dockGlyph(iconSize, theme.iconWeak, right: target.isRight))
        return icon(key, accessibility: label, help: help, size: size, radius: 4, glyph: glyph, action: .setLayout(target))
    }

    private func pinnedControls(_ key: String, top: Float, right: Float, size: Float, iconSize: Float) -> Element {
        let version = panelVersion(layout, savedLayout, top, window.capture == .frozen, exportEnabled, exportBusy,
                                   window.hasFrames, forcedCompact, closeHint, actionSinkID, theme)
        return memoWithHash("\(key)-controls", version) {
            var controls = row().key("\(key)-controls").pin(top: top, right: right).gap(2).itemsCenter().shrink(0)
            let full = !layout.isCompact
            if full {
                controls = controls.child(dockIcon(layout.isBottom ? "bf-flip" : "rf-flip",
                                                  target: layout.toggleEdge, size: size, iconSize: layout.isBottom ? 12 : 11))
            } else if layout.isRight && forcedCompact {
                // The expand toggle is intentionally absent on narrow displays.
                // Keep a direct route back to the user's saved bottom density.
                controls = controls.child(dockIcon("rt-flip", target: savedLayout.toggleEdge,
                                                   size: size, iconSize: 11))
            }
            if layout.isBottom || full {
                controls = controls.child(freezeIcon(full ? "ctl-pause" : "bt-freeze", size: size,
                                                    iconSize: layout.isBottom ? 11 : 10.5))
                if exportEnabled {
                    controls = controls.child(exportIcon(full ? "ctl-export" : "bt-export", size: size,
                                                        iconSize: layout.isBottom ? 12.5 : 11.5))
                }
            }
            return toggleAndClose(key, controls: controls, size: size, iconSize: iconSize)
        }
    }

    private func toggleAndClose(_ key: String, controls: Element, size: Float, iconSize: Float) -> Element {
        var controls = controls
        if !forcedCompact {
            let angle: Float = switch layout {
            case .bottomTape: 0
            case .bottomFull: .pi
            case .rightTape: -.pi / 2
            case .rightFull: .pi / 2
            }
            var glyph = el().key("\(key)-toggle-glyph").size(iconSize, iconSize).origin(0.5, 0.5)
                .rotate(angle).animate(MotionTokens.SNAP).shape(chevronGlyph(iconSize, theme.iconWeak))
            if layout.isRight { glyph = glyph.mirrorInRtl() }
            let compact = layout.isCompact
            let button = icon("\(key)-toggle",
                              accessibility: compact ? "Expand performance panel" : "Collapse performance panel to tape",
                              help: compact ? "Expand full performance monitor" : "Collapse to compact tape",
                              size: size, radius: 4, glyph: glyph, action: .setLayout(layout.toggleCompact))
                .expanded(!compact)
            controls = controls.child(button)
        }
        let close = el().size(11.5, 11.5).shape(closeGlyph(11.5, theme.iconWeak))
        let help = "Hide performance monitor" + (closeHint.map { " (\($0))" } ?? "")
        return controls.child(icon("\(key)-close", accessibility: "Close performance monitor", help: help,
                                   size: size, radius: 4, glyph: close, action: .close))
    }

    func captureControls() -> Element {
        let armed = window.capture == .armedTrigger
        func glyph(_ shape: Shape) -> Element { el().size(12, 12).shape(shape) }
        let trigger = icon("ctl-trig", accessibility: armed ? "Disarm auto-freeze on slow frame" : "Auto-freeze on slow frame",
                           help: "Auto-freeze on slow frame", size: 20, radius: 4,
                           glyph: glyph(boltGlyph(armed ? theme.amber : theme.iconWeak)),
                           action: .control(armed ? .resume : .arm)).checked(armed)
        let reset = icon("ctl-reset", accessibility: "Clear rolling window", help: "Clear rolling window",
                         size: 20, radius: 4, glyph: glyph(resetGlyph(theme.iconWeak)), action: .control(.clear))
        let copy = icon("ctl-copy", accessibility: "Copy plain-text summary", help: "Copy plain-text summary",
                        size: 20, radius: 4, glyph: glyph(copyGlyph(theme.iconWeak)), action: .copySummary)
        return row().key("perf-controls").gap(2).itemsCenter().shrink(0).child(trigger).child(reset).child(copy)
    }
}

private func boltGlyph(_ color: Color) -> Shape {
    Shape().strokeWith([[9, 1.8], [3.6, 9], [7.8, 9], [7, 14.2], [12.4, 7], [8.2, 7]]
        .map { Vec2($0[0] * 0.75, $0[1] * 0.75) }, closed: true, width: 1.15, cap: .round, color: color)
}

private func copyGlyph(_ color: Color) -> Shape {
    func p(_ x: Float, _ y: Float) -> Vec2 { Vec2(x * 0.75, y * 0.75) }
    return Shape().strokeWith([p(5.4, 5.4), p(13, 5.4), p(13, 13.4), p(5.4, 13.4)],
                              closed: true, width: 1.1, cap: .round, color: color)
        .strokeWith([p(10.6, 5.4), p(10.6, 2.6), p(2.8, 2.6), p(2.8, 10.6), p(5.4, 10.6)],
                    closed: false, width: 1.1, cap: .round, color: color)
}

private func resetGlyph(_ color: Color) -> Shape {
    let points = (0...16).map { i -> Vec2 in
        let angle = Float.pi * (1 - (318.0 / 180.0) * Float(i) / 16)
        return Vec2(6 + 3.6 * cosf(angle), 6 + 3.6 * sinf(angle))
    }
    return Shape().strokeWith(points, closed: false, width: 1.15, cap: .round, color: color)
        .strokeWith([Vec2(2.25, 1.95), Vec2(2.25, 3.9), Vec2(4.2, 3.9)],
                    closed: false, width: 1.15, cap: .round, color: color)
}

private func dockGlyph(_ size: Float, _ color: Color, right: Bool) -> Shape {
    let unit = size / 16
    func p(_ x: Float, _ y: Float) -> Vec2 { Vec2(x * unit, y * unit) }
    let frame = [p(2.2, 2.8), p(13.8, 2.8), p(13.8, 13.2), p(2.2, 13.2)]
    return Shape().strokeWith(frame, closed: true, width: 1.1, cap: .round, color: color)
        .segment(right ? p(10, 2.8) : p(2.2, 10), right ? p(10, 13.2) : p(13.8, 10),
                 width: 1.1, cap: .round, color: color)
}

private func chevronGlyph(_ size: Float, _ color: Color) -> Shape {
    let unit = size / 16
    return Shape().stroke([Vec2(4.5 * unit, 9.5 * unit), Vec2(8 * unit, 6.5 * unit),
                           Vec2(11.5 * unit, 9.5 * unit)], width: 1, color: color)
}

private func closeGlyph(_ size: Float, _ color: Color) -> Shape {
    let m = size * 0.27, hi = size - m
    return Shape().line(Vec2(m, m), Vec2(hi, hi), width: 1, cap: .round, color: color)
        .line(Vec2(hi, m), Vec2(m, hi), width: 1, cap: .round, color: color)
}

private func downloadGlyph(_ size: Float, _ color: Color) -> Shape {
    let c = size * 0.5, top = size * 0.18, tip = size * 0.64
    let arm = size * 0.22, base = size * 0.82, edge = size * 0.2
    let head = [Vec2(c - arm, tip - arm), Vec2(c, tip), Vec2(c + arm, tip - arm)]
    return Shape().line(Vec2(c, top), Vec2(c, tip), width: 1.2, cap: .round, color: color)
        .stroke(head, width: 1.2, color: color)
        .line(Vec2(edge, base), Vec2(size - edge, base), width: 1.2, cap: .round, color: color)
}

private func pauseGlyph(_ size: Float, _ color: Color) -> Shape {
    let top = size * 0.24, end = size * 0.76, left = size * 0.36, right = size * 0.64
    return Shape().line(Vec2(left, top), Vec2(left, end), width: 1.4, cap: .round, color: color)
        .line(Vec2(right, top), Vec2(right, end), width: 1.4, cap: .round, color: color)
}

private func playGlyph(_ size: Float, _ color: Color) -> Shape {
    let left = size * 0.32
    return Shape().fill([Vec2(left, size * 0.24), Vec2(size * 0.76, size * 0.5),
                         Vec2(left, size * 0.76)], color: color)
}
