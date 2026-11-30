import Foundation
import Rune
import RuneKit

/// Dense and roomy `Kit.metrics` themes, flat / bordered `Switch` chrome, and overlay metrics
/// (`examples/kit-gallery/src/stories/{metrics,overlay_metrics}.rs`).

private func setKitRadius(_ k: inout Kit, xs: Float, sm: Float, md: Float, lg: Float, xl: Float) {
    k.radius.xs = xs
    k.radius.sm = sm
    k.radius.md = md
    k.radius.lg = lg
    k.radius.xl = xl
}

private func denseMetricsKit(_ base: Kit) -> Kit {
    var k = base
    setKitRadius(&k, xs: 2.0, sm: 3.0, md: 4.0, lg: 6.0, xl: 8.0)
    k.elevation.switchOff.removeAll()
    k.elevation.switchOn.removeAll()
    k.elevation.elements.removeAll()
    var seg = SegmentedMetrics.kit(k)
    seg.height = 22.0
    seg.paddingX = 8.0
    k.metrics.segmented = seg
    k.metrics.disclosureHeaderHeight = 24.0
    var p = ProgressMetrics.kit(k)
    p.height = 5.0
    p.borderWidth = 0.0
    k.metrics.progress = p
    k.metrics.dividerThickness = 0.5
    var kb = KeybindMetrics.kit(k)
    kb.height = 12.0
    kb.paddingX = 3.0
    k.metrics.keybind = kb
    k.metrics.textAreaMinHeight = 52.0
    var stdSw = StandardSwitchMetrics.kit(k)
    stdSw.trackWidth = 24.0
    stdSw.trackHeight = 14.0
    stdSw.thumb = 12.0
    k.metrics.standardSwitch = stdSw
    var swLook = SwitchLook.flat(k)
    swLook.trackBorder = 1.0
    swLook.trackBorderOff = k.c.borderStrong
    swLook.trackBorderOn = .transparent
    k.metrics.switchLook = swLook
    return k
}

private func roomyMetricsKit(_ base: Kit) -> Kit {
    var k = base
    setKitRadius(&k, xs: 4.0, sm: 6.0, md: 10.0, lg: 12.0, xl: 14.0)
    k.elevation.switchOff.removeAll()
    k.elevation.switchOn.removeAll()
    k.elevation.elements.removeAll()
    var seg = SegmentedMetrics.kit(k)
    seg.height = 36.0
    seg.paddingX = 16.0
    k.metrics.segmented = seg
    k.metrics.disclosureHeaderHeight = 42.0
    var p = ProgressMetrics.kit(k)
    p.height = 12.0
    p.borderWidth = 1.5
    k.metrics.progress = p
    k.metrics.dividerThickness = 2.0
    var kb = KeybindMetrics.kit(k)
    kb.height = 20.0
    kb.paddingX = 7.0
    k.metrics.keybind = kb
    k.metrics.textAreaMinHeight = 108.0
    var stdSw = StandardSwitchMetrics.kit(k)
    stdSw.trackWidth = 36.0
    stdSw.trackHeight = 20.0
    stdSw.thumb = 16.0
    stdSw.inset = 2.0
    k.metrics.standardSwitch = stdSw
    var swLook = SwitchLook.flat(k)
    swLook.trackBorder = 1.5
    swLook.trackBorderOff = k.c.borderStrong
    swLook.trackBorderOn = k.c.borderFocus
    k.metrics.switchLook = swLook
    return k
}

private func metricsSampleColumn(
    _ s: GalleryState,
    title: String,
    prefix: String,
    kit k: Kit
) -> El<GalleryState> {
    let segKey = "\(prefix)-seg"
    let segSel = Int(s.picked(segKey, "0")) ?? 0
    let swKey = "\(prefix)-sw"
    let stdKey = "\(prefix)-std"
    let colKey = "\(prefix)-col"
    let accKey = "\(prefix)-acc"

    return col()
        .key(prefix)
        .w(210.0)
        .gap(10.0)
        .child(galleryCaption(k, title))
        .child(
            SegmentedControl<GalleryState>(labels: ["List", "Grid"], selected: segSel)
                .label("\(title) view")
                .width(nil)
                .onPick { state, i, _ in state.pick[segKey] = "\(i)" }
                .build(k)
        )
        .child(
            row()
                .gap(12.0)
                .itemsCenter()
                .child(
                    Switch<GalleryState>(checked: !s.is(swKey))
                        .label("Compact")
                        .onToggle { $0.flip(swKey) }
                        .build(k)
                        .key(swKey)
                )
                .child(
                    Switch<GalleryState>(checked: !s.is(stdKey))
                        .standard()
                        .label("Std")
                        .onToggle { $0.flip(stdKey) }
                        .build(k)
                        .key(stdKey)
                )
        )
        .child(Progress<GalleryState>(value: 0.65).label("Build").showValue().build(k, key: "\(prefix)-prog"))
        .child(Divider.horizontal().build(k))
        .child(
            row()
                .gap(8.0)
                .itemsCenter()
                .child(RuneKit.Keybind(["⌘", "K"]).build(k).key("\(prefix)-kb1"))
                .child(RuneKit.Keybind(["Shift", "P"]).build(k).key("\(prefix)-kb2"))
        )
        .child(
            Collapsible<GalleryState>("Details", isOpen: s.is(colKey))
                .onToggle { $0.flip(colKey) }
                .child(text("Metrics scale this header.").font(k.ty.small).color(k.c.textMuted))
                .build(k)
                .key(colKey)
        )
        .child(
            Accordion<GalleryState>()
                .item(
                    AccordionSection<GalleryState>("Section")
                        .expanded(s.is(accKey))
                        .onToggle { $0.flip(accKey) }
                        .child(row().py(6.0).child(text("Accordion body.").font(k.ty.small).color(k.c.textMuted)))
                )
                .build(k)
                .key(accKey)
        )
        .child(
            TextArea<GalleryState>(key: "\(prefix)-ta", \.dummyEdit)
                .rows(2)
                .width(nil)
                .placeholder("Notes")
                .build(k)
        )
}

public func metricsThemes(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let dense = denseMetricsKit(k)
    let roomy = roomyMetricsKit(k)
    return row()
        .gap(20.0)
        .itemsStart()
        .child(metricsSampleColumn(s, title: "Default", prefix: "def", kit: k))
        .child(metricsSampleColumn(s, title: "Dense + flat", prefix: "dense", kit: dense))
        .child(metricsSampleColumn(s, title: "Roomy + flat", prefix: "roomy", kit: roomy))
}

public func switchFlat(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    var flatBordered = k
    flatBordered.elevation.switchOff.removeAll()
    flatBordered.elevation.switchOn.removeAll()
    flatBordered.elevation.elements.removeAll()
    var look1 = SwitchLook.flat(k)
    look1.trackBorder = 1.0
    look1.trackBorderOff = k.c.borderStrong
    look1.trackBorderOn = .transparent
    flatBordered.metrics.switchLook = look1

    var bothBordered = k
    bothBordered.elevation.switchOff.removeAll()
    bothBordered.elevation.switchOn.removeAll()
    bothBordered.elevation.elements.removeAll()
    var look2 = SwitchLook.flat(k)
    look2.trackBorder = 1.5
    look2.trackBorderOff = k.c.borderStrong
    look2.trackBorderOn = k.c.borderFocus
    bothBordered.metrics.switchLook = look2

    let states: [(String, ControlVisualState)] = [
        ("Rest", .rest), ("Hover", .hover), ("Pressed", .pressed), ("Focus", .focus), ("Disabled", .disabled),
    ]
    func band(_ name: String, kit: Kit, web: Bool, perInstanceFlat: Bool) -> El<GalleryState> {
        var r: El<GalleryState> = row().gap(12.0).itemsCenter().child(galleryCaption(k, name).w(128.0))
        for (stName, st) in states {
            for on in [false, true] {
                var sw = Switch<GalleryState>(checked: on)
                    .label("\(name) \(stName) \(on ? "on" : "off")")
                    .hideLabel()
                    .state(st)
                if web { sw = sw.web() }
                if perInstanceFlat { sw = sw.flat() }
                r = r.child(sw.build(kit).key("sw-\(name)-\(stName)-\(on ? "on" : "off")"))
            }
        }
        return r
    }

    return col()
        .gap(12.0)
        .child(
            row()
                .gap(16.0)
                .itemsCenter()
                .child(Switch<GalleryState>(checked: !s.is("sf-raised")).label("Raised").onToggle { $0.flip("sf-raised") }.build(k).key("sf-raised"))
                .child(Switch<GalleryState>(checked: !s.is("sf-flat")).flat().label("Switch::flat()").onToggle { $0.flip("sf-flat") }.build(k).key("sf-flat"))
                .child(Switch<GalleryState>(checked: !s.is("sf-border")).label("Flat + off border").onToggle { $0.flip("sf-border") }.build(flatBordered).key("sf-border"))
                .child(Switch<GalleryState>(checked: !s.is("sf-both")).label("Flat + both borders").onToggle { $0.flip("sf-both") }.build(bothBordered).key("sf-both"))
        )
        .child(band("Raised compact", kit: k, web: false, perInstanceFlat: false))
        .child(band("Flat compact", kit: k, web: false, perInstanceFlat: true))
        .child(band("Flat + off border", kit: flatBordered, web: false, perInstanceFlat: false))
        .child(band("Flat + both borders", kit: bothBordered, web: false, perInstanceFlat: false))
        .child(band("Flat web", kit: flatBordered, web: true, perInstanceFlat: false))
}

// MARK: - Overlay Metrics (`stories/overlay_metrics.rs`)

private func overlayMetricsKit(_ base: Kit, preset: String) -> Kit {
    var k = base
    switch preset {
    case "dense":
        setKitRadius(&k, xs: 2.0, sm: 3.0, md: 4.0, lg: 6.0, xl: 8.0)
        var dm = DialogMetrics.kit(k)
        dm.padding = 12.0
        k.metrics.dialog = dm
        var pr = PopupRowMetrics.kit(k)
        pr.height = 22.0
        k.metrics.popupRow = pr
        var sm = SelectMetrics.kit(k)
        sm.chevron = 14.0
        sm.chevronBox = 16.0
        k.metrics.select = sm
        var pm = PopoverMetrics.kit(k)
        pm.minWidth = 160.0
        pm.maxWidth = 240.0
        k.metrics.popover = pm
        var mm = MenuMetrics.kit(k)
        mm.standardPadding = 2.0
        mm.standardSeparatorAbove = 2.0
        mm.standardSeparatorBelow = 2.0
        mm.standardInnerBorder = 0.0
        k.metrics.menu = mm
    case "roomy":
        setKitRadius(&k, xs: 4.0, sm: 8.0, md: 12.0, lg: 16.0, xl: 20.0)
        var dm = DialogMetrics.kit(k)
        dm.padding = 24.0
        dm.title = TextStyle(size: 18.0, weight: 600.0, lineHeight: 24.0)
        k.metrics.dialog = dm
        var pr = PopupRowMetrics.kit(k)
        pr.height = 36.0
        k.metrics.popupRow = pr
        var sm = SelectMetrics.kit(k)
        sm.chevron = 18.0
        sm.chevronBox = 24.0
        k.metrics.select = sm
        var pm = PopoverMetrics.kit(k)
        pm.minWidth = 240.0
        pm.maxWidth = 380.0
        k.metrics.popover = pm
        var mm = MenuMetrics.kit(k)
        mm.padding = 8.0
        mm.standardPadding = 10.0
        mm.separatorAbove = 6.0
        mm.separatorBelow = 6.0
        mm.standardSeparatorAbove = 8.0
        mm.standardSeparatorBelow = 8.0
        k.metrics.menu = mm
    default:
        break
    }
    return k
}

public func overlaysMetrics(_ s: GalleryState, _ base: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let preset = s.picked("overlay-metrics-preset", "dense")
    let k = overlayMetricsKit(base, preset: preset)
    let idx: Int
    switch preset {
    case "default": idx = 0
    case "roomy": idx = 2
    default: idx = 1
    }
    let switcher = SegmentedControl<GalleryState>(labels: ["Default", "Dense", "Roomy"], selected: idx)
        .onPick { state, i, _ in
            let v = i == 0 ? "default" : (i == 2 ? "roomy" : "dense")
            state.pick["overlay-metrics-preset"] = v
        }
        .build(base)

    let prepend = s.is("om-prepend")
    let menuOpen = s.isOpen("om-menu")
    var menu = Menu<GalleryState>("om-menu")
        .label("Themed actions")
        .trigger(
            Button<GalleryState>(key: "om-menu-btn", "Open Menu")
                .variant(.outline)
                .expanded(menuOpen)
                .onPress { $0.toggleOpen("om-menu") }
                .build(k)
        )
        .open(menuOpen)
        .onClose { $0.open = nil }
    if prepend {
        menu = menu.item(MenuItem<GalleryState>("Pinned item").key("om-pinned").onSelect { $0.flip("om-prepend") })
    }
    let menuEl = menu
        .item(MenuItem<GalleryState>("Add").key("om-add").onSelect { $0.open = nil })
        .separatorKeyed("om-sep")
        .item(MenuItem<GalleryState>("Arrange").key("om-arrange").onSelect { $0.open = nil })
        .item(MenuItem<GalleryState>("Delete").key("om-delete").danger(true).onSelect { $0.open = nil })
        .build(kit: k, layer: &layer)

    let selChoice = s.picked("om-select", "Medium")
    let selectEl = Select<GalleryState>(
        "om-select",
        options: ["Compact", "Medium", "Spacious", "Extra wide", "Custom", "Auto", "System", "Fixed"]
    )
    .label("Density")
    .appearance(.field)
    .width(200.0)
    .current(selChoice)
    .open(s.isOpen("om-select"))
    .onToggle { $0.toggleOpen("om-select") }
    .onClose { $0.open = nil }
    .onChoose { state, v, _ in
        state.pick["om-select"] = v
        state.open = nil
    }
    .build(kit: k, layer: &layer)

    let popEl = Popover<GalleryState>("om-popover")
        .trigger(
            Button<GalleryState>(key: "om-pop-btn", "Open Popover")
                .variant(.outline)
                .onPress { $0.toggleOpen("om-popover") }
                .build(k)
        )
        .title("Popover limits")
        .description("Width clamps from Kit::metrics.popover.")
        .child(galleryOverlayText(k, "Content sized inside min_width..max_width."))
        .open(s.isOpen("om-popover"))
        .onClose { $0.open = nil }
        .build(kit: k, layer: &layer)

    let dialogBtn = Button<GalleryState>(key: "om-dlg-btn", "Open Dialog")
        .variant(.outline)
        .onPress { $0.toggleOpen("om-dialog") }
        .build(k)
    Dialog<GalleryState>("om-dialog", "Themed dialog")
        .description("Radius, header padding, and title style come from Kit::metrics.dialog.")
        .fit()
        .open(s.isOpen("om-dialog"))
        .onClose { $0.open = nil }
        .child(
            row()
                .wFull()
                .p(16.0)
                .justifyEnd()
                .child(Button<GalleryState>(key: "om-dlg-done", "Done").onPress { $0.open = nil }.build(k))
        )
        .build(kit: k, layer: &layer)

    let list = PopupList<GalleryState>("om-list", anchor: "")
        .label("Popup rows")
        .maxHeight(150.0)
        .items([
            PopupItem<GalleryState>("menu", "Compact menu rows").description("PopupRowMetrics"),
            PopupItem<GalleryState>("select", "Select listbox rows").description("Scales max height"),
            PopupItem<GalleryState>("popup", "PopupList rows").description("Shared virtual height"),
        ])
        .active(0)
        .buildList(kit: k)

    return col()
        .gap(12.0)
        .itemsStart()
        .child(
            row()
                .gap(12.0)
                .itemsCenter()
                .child(switcher)
                .child(
                    Button<GalleryState>(prepend ? "Remove top item" : "Prepend menu item")
                        .variant(.ghost)
                        .controlSize(.small)
                        .onPress { $0.flip("om-prepend") }
                        .build(base)
                )
        )
        .child(row().gap(10.0).itemsCenter().child(menuEl).child(selectEl).child(popEl).child(dialogBtn))
        .child(
            col()
                .w(320.0)
                .p(4.0)
                .rounded(k.radius.md)
                .bg(k.c.layer01)
                .border(1.0, k.c.borderWeak)
                .child(list)
        )
}
