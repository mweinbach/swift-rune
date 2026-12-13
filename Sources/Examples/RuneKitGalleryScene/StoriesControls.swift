import Foundation
import OpenCodeTheme
import Rune
import RuneKit

// MARK: - Buttons & Icon Buttons

private let galleryControlSizes: [(name: String, size: ControlSize, buttonID: String, iconID: String)] = [
    ("Mini", .mini, "mini", "mini"), ("Small", .small, "small", "sm"),
    ("Regular", .regular, "regular", "md"), ("Large", .large, "large", "lg"),
    ("Extra large", .extraLarge, "xl", "xl"),
]

private let galleryButtonVariants: [(String, ButtonVariant)] = [
    ("neutral", .neutral), ("danger", .danger), ("warning", .warning), ("contrast", .contrast),
    ("submit", .submit), ("ghost", .ghost), ("ghost-muted", .ghostMuted),
    ("ghost-faint", .ghostFaint), ("loading", .loading),
]

func buttonPlayground(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(Button<GalleryState>(key: "btn-play", "Button").onPress { $0.flip("btn-play") }.build(k).traceByPosition())
}

func buttonVariants(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    galleryFlex(12).children(galleryButtonVariants.map { id, variant in
        let name = id.replacingOccurrences(of: "-", with: " ")
        let title = name.prefix(1).uppercased() + name.dropFirst()
        var button = Button<GalleryState>(key: "bv-\(id)", title).variant(variant)
        if variant == .ghostMuted || variant == .ghostFaint {
            button = button.leadingIcon(OpenCodeIcons.edit)
        }
        return button.build(k).traceByPosition()
    })
}

func buttonSizes(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    galleryFlex(12).children(galleryControlSizes.map { item in
        Button<GalleryState>(key: "bs-\(item.buttonID)", item.name).controlSize(item.size).build(k).traceByPosition()
    })
}

func buttonIcon(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    galleryFlex(12)
        .child(Button<GalleryState>(key: "btn-icon", "Regular").leadingIcon(OpenCodeIcons.plus).build(k).traceByPosition())
        .child(Button<GalleryState>(key: "btn-icon-large", "Large").variant(.contrast)
            .controlSize(.large).leadingIcon(OpenCodeIcons.plus).build(k).traceByPosition())
}

func buttonShortcuts(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    col()
        .gap(12.0)
        .child(
            galleryFlex(12.0)
                .child(Button<GalleryState>(key: "sc-save", "Save").shortcut("cmd+s").showShortcut().build(k).traceByPosition())
                .child(Button<GalleryState>(key: "sc-end", "End it now").variant(.contrast).shortcut("⏎").showShortcut().build(k).traceByPosition())
                .child(Button<GalleryState>(key: "sc-submit", "Submit").variant(.submit).shortcut("cmd+enter").showShortcut().build(k).traceByPosition())
                .child(Button<GalleryState>(key: "sc-end-run", "End run").variant(.danger).shortcut("cmd+d").showShortcut().build(k).traceByPosition())
                .child(Button<GalleryState>(key: "sc-retry", "Retry").variant(.warning).shortcut("cmd+r").showShortcut().build(k).traceByPosition())
        )
        .child(
            galleryFlex(12.0)
                .child(Button<GalleryState>(key: "sc-new", "New").leadingIcon(OpenCodeIcons.plus).variant(.outline).shortcut("cmd+n").showShortcut().build(k).traceByPosition())
                .child(Button<GalleryState>(key: "sc-stay", "Stay").variant(.ghost).shortcut("esc").showShortcut().build(k).traceByPosition())
                .child(Button<GalleryState>(key: "sc-edit", "Edit").variant(.ghostMuted).shortcut("E").showShortcut().build(k).traceByPosition())
                .child(Button<GalleryState>(key: "sc-more", "More").variant(.ghostFaint).shortcut("M").showShortcut().build(k).traceByPosition())
                .child(Button<GalleryState>(key: "sc-dis", "Disabled").shortcut("cmd+k").showShortcut().disabled(true).build(k).traceByPosition())
        )
}

func buttonFocus(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let last = s.picked("btn-focus", "None")
    let kbdOnly: El<GalleryState> = col()
        .gap(8.0)
        .itemsStart()
        .child(text("El::keyboard_focus_only()").font(k.ty.uiMedium).color(k.c.textBase))
        .child(
            row()
                .gap(8.0)
                .child(
                    Button<GalleryState>("Toolbar action")
                        .variant(.contrast)
                        .onPress { $0.pick["btn-focus"] = "Toolbar action" }
                        .build(k)
                        .key("kbd-only-btn")
                        .keyboardFocusOnly()
                )
                .child(
                    Button<GalleryState>("Normal button")
                        .variant(.outline)
                        .onPress { $0.pick["btn-focus"] = "Normal button" }
                        .build(k)
                        .key("normal-focus-btn")
                )
        )
        .child(
            text("Last pressed: \(last) — click Toolbar action without taking focus; Tab visits both.")
                .font(k.ty.small)
                .color(k.c.textMuted)
        )
    let ringRadii: El<GalleryState> = col()
        .gap(8.0)
        .itemsStart()
        .child(text("El::focus_ring_radius(f32)").font(k.ty.uiMedium).color(k.c.textBase))
        .child(
            row()
                .gap(12.0)
                .child(
                    Button<GalleryState>("Pill ring")
                        .variant(.contrast)
                        .build(k)
                        .key("pill-ring-btn")
                        .rounded(999.0)
                        .focusRingRadius(999.0)
                )
                .child(
                    Button<GalleryState>("4pt box, 8pt ring")
                        .variant(.outline)
                        .build(k)
                        .key("row-ring-btn")
                        .rounded(4.0)
                        .focusRing(2.0, offset: 2.0, k.c.borderFocus)
                        .focusRingRadius(8.0)
                )
                .child(
                    Button<GalleryState>("Square ring (0pt)")
                        .variant(.outline)
                        .build(k)
                        .key("square-ring-btn")
                        .rounded(6.0)
                        .focusRingRadius(0.0)
                )
        )
        .child(
            text("Tab through these buttons to compare pill, 8pt and square focus rings.")
                .font(k.ty.small)
                .color(k.c.textMuted)
        )
    return col().gap(20.0).itemsStart().child(kbdOnly).child(ringRadii)
}

private let galleryButtonStates: [(String, ControlVisualState)] = [
    ("default", .rest), ("hover", .hover), ("pressed", .pressed), ("focus", .focus), ("disabled", .disabled),
]

private func galleryStateGrid(
    _ k: Kit, variants: [(String, ButtonVariant)],
    render: (String, String, ButtonVariant, ControlVisualState) -> El<GalleryState>
) -> El<GalleryState> {
    var grid: El<GalleryState> = col().gap(12)
    for (name, variant) in variants {
        var controls: El<GalleryState> = row().gap(8).flexWrap(true)
        for (label, state) in galleryButtonStates {
            controls = controls.child(render("\(name)-\(label)", label, variant, state))
        }
        let title = name.split(separator: "-").map { $0.capitalized }.joined(separator: "-")
        grid = grid.child(col().gap(8).child(galleryCaption(k, title)).child(controls))
    }
    return grid
}

func buttonAllStates(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    galleryStateGrid(k, variants: galleryButtonVariants) { key, label, variant, state in
        Button<GalleryState>(key: key, label.capitalized).variant(variant).state(state).build(k)
    }
}

func iconButtonPlayground(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(IconButton<GalleryState>(key: "ib-play", svg: OpenCodeIcons.plus).label("Add").build(k))
}

func iconButtonVariants(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    func add(_ id: String, _ variant: ButtonVariant) -> El<GalleryState> {
        IconButton<GalleryState>(key: "ibv-\(id)", svg: OpenCodeIcons.plus).label("Add").variant(variant).build(k)
    }
    return galleryFlex(12)
        .child(add("neutral", .neutral))
        .child(add("contrast", .contrast))
        .child(IconButton<GalleryState>(key: "ibv-submit", svg: OpenCodeIcons.arrowUp)
            .label("Send").variant(.submit).build(k))
        .child(add("ghost", .ghost))
        .child(add("danger", .danger)) // Additional Swift variant.
}

func iconButtonSizes(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    galleryFlex(12).children(galleryControlSizes.map { item in
        IconButton<GalleryState>(key: "ibs-\(item.iconID)", svg: OpenCodeIcons.plus)
            .label("Add").controlSize(item.size).build(k)
    })
}

func iconButtonAllStates(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    // Keep the additional Swift danger variant alongside the core gallery.
    galleryStateGrid(k, variants: [
        ("neutral", .neutral), ("contrast", .contrast), ("submit", .submit), ("ghost", .ghost), ("danger", .danger),
    ]) { key, _, variant, state in
        IconButton<GalleryState>(key: key, svg: OpenCodeIcons.plus).label("Add").variant(variant).state(state).build(k)
    }
}

// MARK: - Switches, Checkboxes, Radios

private func onByDefault(_ s: GalleryState, _ key: String) -> Bool {
    !s.is(key)
}

func switchBasic(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(Switch<GalleryState>(checked: onByDefault(s, "sw")).label("Enable notifications")
        .onToggle { $0.flip("sw") }.build(k, key: "sw"))
}

func switchAppearances(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    col().gap(12)
        .child(Switch<GalleryState>(checked: onByDefault(s, "std")).label("Standard").standard()
            .onToggle { $0.flip("std") }.build(k, key: "std"))
        .child(Switch<GalleryState>(checked: onByDefault(s, "cmp")).label("Compact")
            .onToggle { $0.flip("cmp") }.build(k, key: "cmp"))
}

func switchStates(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    col().gap(12)
        .child(Switch<GalleryState>(checked: onByDefault(s, "a")).label("Enabled")
            .onToggle { $0.flip("a") }.build(k, key: "a"))
        .child(Switch<GalleryState>(checked: s.is("b")).label("Disabled")
            .onToggle { $0.flip("b") }.build(k, key: "b"))
        .child(Switch<GalleryState>(checked: false).label("Disabled switch").disabled(true).build(k, key: "c"))
}

func switchSizes(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    var c: El<GalleryState> = col().gap(12)
    for item in galleryControlSizes {
        let key = "size-\(item.name)"
        func sample(_ on: Bool) -> Switch<GalleryState> {
            Switch(checked: on).label(item.name).hideLabel().controlSize(item.size)
        }
        c = c.child(
            row().gap(12).itemsCenter()
                .child(galleryCaption(k, item.name).w(80))
                .child(sample(s.is(key)).onToggle { $0.flip(key) }.build(k, key: key))
                .child(sample(true).build(k, key: "\(key)-on"))
                .child(sample(false).state(.hover).build(k, key: "\(key)-off"))
                .child(sample(true).state(.pressed).build(k, key: "\(key)-pressed"))
        )
    }
    return c
}

func switchWeb(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let states: [(String, ControlVisualState)] = [
        ("Rest", .rest), ("Hover", .hover), ("Focus", .focus), ("Disabled", .disabled),
    ]
    var c: El<GalleryState> = col().gap(12)
        .child(
            row().gap(12).itemsCenter()
                .child(galleryCaption(k, "Live").w(80))
                .child(Switch<GalleryState>(checked: s.is("web")).web().label("Web").hideLabel()
                    .onToggle { $0.flip("web") }.build(k, key: "web-live"))
        )
    for (name, state) in states {
        c = c.child(
            row().gap(16).itemsCenter()
                .child(galleryCaption(k, name).w(80))
                .child(Switch<GalleryState>(checked: false).web().label("\(name) off").hideLabel()
                    .state(state).build(k, key: "web-\(name)-0"))
                .child(Switch<GalleryState>(checked: true).web().label("\(name) on").hideLabel()
                    .state(state).build(k, key: "web-\(name)-1"))
        )
    }
    return c
}

func switchHiddenLabel(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(Switch<GalleryState>(checked: onByDefault(s, "sw")).label("Hidden label").hideLabel()
        .onToggle { $0.flip("sw") }.build(k, key: "sw-hidden"))
}

func checkboxBasic(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(Checkbox<GalleryState>(checked: onByDefault(s, "cb")).label("Checkbox")
        .onToggle { $0.flip("cb") }.build(k, key: "cb"))
}

func checkboxStates(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    col().gap(12)
        .child(Checkbox<GalleryState>(checked: onByDefault(s, "a")).label("Checked")
            .onToggle { $0.flip("a") }.build(k, key: "cb-a"))
        .child(Checkbox<GalleryState>(checked: s.is("b")).label("Unchecked")
            .onToggle { $0.flip("b") }.build(k, key: "cb-b"))
        .child(Checkbox<GalleryState>(checked: false).label("Disabled").disabled(true).build(k, key: "cb-dis"))
        .child(Checkbox<GalleryState>(checked: s.is("d")).label("With description").description("Helper text")
            .onToggle { $0.flip("d") }.build(k, key: "cb-d"))
}

func checkboxCustomIcon(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(Checkbox<GalleryState>(checked: onByDefault(s, "cb")).label("Custom icon")
        .icon(OpenCodeIcons.check).onToggle { $0.flip("cb") }.build(k, key: "cb-custom"))
}

func checkboxHiddenLabel(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(Checkbox<GalleryState>(checked: s.is("cb")).label("Hidden label").hideLabel()
        .onToggle { $0.flip("cb") }.build(k, key: "cb-hidden"))
}

private func galleryRadioGroup(
    _ s: GalleryState, _ k: Kit, key: String, label: String, initial: String,
    options: [(String, String, String?)], disabled: Bool = false, invalid: String? = nil
) -> El<GalleryState> {
    let current = s.picked(key, initial)
    var group = RadioGroup<GalleryState>().label(label).disabled(disabled)
    if let invalid { group = group.invalid(true).description(invalid) }
    for (id, title, detail) in options {
        var item = RadioItem<GalleryState>(label: title, checked: current == id)
            .onSelect { $0.pick[key] = id }
        if let detail { item = item.description(detail) }
        group = group.item(item)
    }

    // Keep the original value-based Swift automation IDs when using the full Kit group.
    var root = group.build(k, key: key)
    if let index = root.children.firstIndex(where: { $0.keyId == "\(key)-items" }) {
        var items = root.children[index]
        for (child, option) in zip(items.children.indices, options) {
            items.children[child] = items.children[child].key("\(key)-\(option.0)")
        }
        root.children[index] = items
    }
    return root
}

func radioBasic(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    galleryRadioGroup(s, k, key: "freq", label: "Notification frequency", initial: "daily", options: [
        ("daily", "Daily", "Once per day at 9am."),
        ("weekly", "Weekly", "Every Monday morning."),
        ("never", "Never", "No notifications."),
    ])
}

func radioControlled(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let current = s.picked("ctl", "daily")
    return col().gap(12)
        .child(galleryRadioGroup(s, k, key: "ctl", label: "Controlled", initial: "daily", options: [
            ("daily", "Daily", nil), ("weekly", "Weekly", nil), ("never", "Never", nil),
        ]))
        .child(text("Value: \(current)").font(TextStyle(size: 12, weight: 440, lineHeight: 24)).color(k.c.textFaint))
}

func radioStates(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let options: [(String, String, String?)] = [("a", "Option A", nil), ("b", "Option B", nil)]
    let disabledItem = RadioGroup<GalleryState>().label("Disabled item")
        .item(RadioItem(label: "Enabled", checked: s.picked("di", "a") == "a").onSelect { $0.pick["di"] = "a" })
        .item(RadioItem(label: "Disabled", checked: false).disabled(true))
    return col().gap(20)
        .child(galleryRadioGroup(s, k, key: "def", label: "Default", initial: "a", options: [
            ("a", "Option A", nil), ("b", "Option B", "Has a description."),
        ]))
        .child(galleryRadioGroup(s, k, key: "dis-grp", label: "Disabled group", initial: "a",
            options: options, disabled: true))
        .child(disabledItem.build(k, key: "di"))
        .child(galleryRadioGroup(s, k, key: "inv", label: "Invalid", initial: "a",
            options: options, invalid: "Pick one option."))
}

func radioSurfaces(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    func column(_ label: String, _ surface: RadioSurface) -> El<GalleryState> {
        col()
            .gap(20.0)
            .child(
                RadioGroup<GalleryState>()
                    .label(label)
                    .surface(surface)
                    .item(RadioItem<GalleryState>(label: "Default", checked: false))
                    .item(RadioItem<GalleryState>(label: "Selected", checked: true))
                    .item(RadioItem<GalleryState>(label: "Disabled", checked: false).disabled(true))
                    .build(k)
                    .key("rg-\(label)-normal")
            )
            .child(
                RadioGroup<GalleryState>()
                    .label("Invalid")
                    .surface(surface)
                    .invalid(true)
                    .item(RadioItem<GalleryState>(label: "Invalid", checked: false))
                    .build(k)
                    .key("rg-\(label)-invalid")
            )
    }
    return row()
        .gap(32.0)
        .itemsStart()
        .child(column("Base", .base))
        .child(column("Layer 1", .layer1))
}

func sliderBasic(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let vol = s.value("slider-vol", default: 50.0)
    let thumb = s.value("slider-thumb", default: 240.0)
    let scrub = s.value("slider-scrub", default: 42)
    let scrubText = String(format: "%.1f s", scrub)
    let hidden = s.value("slider-hidden", default: 0.65)
    let opacity = s.values["slider-mixed"]
    let opacityText = opacity.map { String(format: "%.0f%%", $0) } ?? "Mixed"
    let sliders: El<GalleryState> = col().gap(16)
        .child(
            row().gap(12.0).itemsCenter()
                .child(
                    Slider<GalleryState>("slider-vol", value: vol)
                        .range(0.0...100.0)
                        .label("Volume")
                        .valueText(String(format: "%.0f%%", vol))
                        .onChange { state, v, _ in state.setValue("slider-vol", v) }
                        .build(k)
                )
                .child(galleryCaption(k, String(format: "%.0f%%", vol)).w(44.0))
        )
        .child(
            row().gap(12.0).itemsCenter()
                .child(
                    Slider<GalleryState>("slider-thumb", value: thumb)
                        .range(160.0...420.0)
                        .step(20.0)
                        .label("Thumbnail size")
                        .valueText(String(format: "%.0f px", thumb))
                        .onChange { state, v, _ in state.setValue("slider-thumb", v) }
                        .build(k)
                )
                .child(galleryCaption(k, String(format: "%.0f px", thumb)).w(52.0))
        )
    return sliders
        .child(
            row().gap(12).itemsCenter()
                .child(
                    Slider<GalleryState>("slider-scrub", value: scrub)
                        .range(0...120)
                        .knobless()
                        .keyboardStep(5)
                        .label("Playback scrub bar")
                        .valueText(scrubText)
                        .onChange { state, v, _ in state.setValue("slider-scrub", v) }
                        .build(k)
                )
                .child(galleryCaption(k, scrubText).w(52))
        )
        .child(
            row().gap(12).itemsCenter()
                .child(
                    Slider<GalleryState>("slider-mixed", value: opacity ?? 50)
                        .range(0...100)
                        .label("Opacity (multi-select)")
                        .valueText(opacityText)
                        .mixed(opacity == nil)
                        .onChange { state, v, done in
                            state.setValue("slider-mixed", v)
                            if done { state.setValue("slider-mixed-committed", v) }
                        }
                        .onCancel { state in
                            // With no committed value the selection returns to Mixed.
                            state.values["slider-mixed"] = state.values["slider-mixed-committed"]
                        }
                        .build(k)
                )
                .child(galleryCaption(k, opacityText).w(48))
        )
        .child(
            row().gap(12.0).itemsCenter()
                .child(galleryCaption(k, "Hidden label").w(88.0))
                .child(
                    Slider<GalleryState>("slider-hidden", value: hidden)
                        .label("Hidden label")
                        .hideLabel()
                        .onChange { state, v, _ in state.setValue("slider-hidden", v) }
                        .build(k)
                )
        )
}

func sliderSizes(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let sizes: [(String, ControlSize)] = [
        ("Mini", .mini),
        ("Small", .small),
        ("Regular", .regular),
        ("Large", .large),
        ("Extra large", .extraLarge),
    ]
    var out: El<GalleryState> = col().gap(12.0)
    for (name, size) in sizes {
        let key = "slider-size-\(name)"
        let v = s.value(key, default: 0.5)
        out = out.child(
            row().gap(12.0).itemsCenter()
                .child(galleryCaption(k, name).w(80.0))
                .child(
                    Slider<GalleryState>(key, value: v)
                        .controlSize(size)
                        .label(name)
                        .hideLabel()
                        .onChange { state, val, _ in state.setValue(key, val) }
                        .build(k)
                )
        )
    }
    return out
}

func sliderStates(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    enum Track { case standard, knobless, mixed }
    let states: [(String, String, ControlVisualState, Track)] = [
        ("Default", "slider-state-default", .rest, .standard),
        ("Hover", "slider-state-hover", .hover, .standard),
        ("Pressed", "slider-state-pressed", .pressed, .standard),
        ("Focus", "slider-state-focus", .focus, .standard),
        ("Disabled", "slider-state-disabled", .disabled, .standard),
        ("Knobless", "slider-state-knobless-knobless", .rest, .knobless),
        ("Knobless focus", "slider-state-knobless-knobless-focus", .focus, .knobless),
        ("Knobless disabled", "slider-state-knobless-knobless-disabled", .disabled, .knobless),
        ("Mixed", "slider-state-mixed-mixed", .rest, .mixed),
        ("Mixed focus", "slider-state-mixed-mixed-focus", .focus, .mixed),
        ("Mixed disabled", "slider-state-mixed-mixed-disabled", .disabled, .mixed),
    ]
    var out: El<GalleryState> = col().gap(12)
    for (name, id, state, track) in states {
        var slider = Slider<GalleryState>(id, value: 0.55).label(name).hideLabel()
        switch track {
        case .standard: break
        case .knobless: slider = slider.knobless()
        case .mixed: slider = slider.valueText("Mixed").mixed()
        }
        out = out.child(
            row().gap(12).itemsCenter()
                .child(galleryCaption(k, name).w(104))
                .child(slider.state(state).build(k))
        )
    }
    return out
}
