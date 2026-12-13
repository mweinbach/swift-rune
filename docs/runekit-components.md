# RuneKit Component Guide & Recipes

`RuneKit` is the batteries-included, WCAG-contrast-checked UI component library built on top of `Rune` and `RuneMotion`. Add `.product(name: "RuneKit", package: "swift-rune")` to your target and `import RuneKit`.

`RuneKitCore` exposes the same component types as `RuneKit`. A theme or extension written for either import works with both. Both products include all widgets by default, even when building without the default media traits. Add the `RuneHeadless` product when you want to supply all visuals yourself. Its controls expose the same state and behavior as `RuneKit.Headless`. For example, this time field binds to a writable key path through a lens.

```swift
import Rune
import RuneHeadless

struct Schedule {
    var time = TimeFieldState.empty()
}

func timeInput(_ s: Schedule) -> El<Schedule> {
    TimeField<Schedule>(s.time).key("start")
        .onEditLens(Lens(\Schedule.time)).build()
}
```

---

### Keeping existing automation and drag behavior

`Headless.Listbox` and `Headless.Menu` now key items by their IDs so a reorder keeps each item’s identity. Use `.keyItemsByIndex()` for tests and scripts that address items by their old numeric keys. `SortableList` lifts a row during a drag. Use `.dragPresentation(.indicator)` to keep the insertion marker. The default auto-scroll interval follows rendered frames. Set a positive duration with `AutoScrollConfig().interval(...)` for a fixed cadence.

Use `SortableItem.withHandle(_:_:_:)` when the row body needs its own gestures. Bind the grip with `handle.bind(...)`. Keyboard reorder and accessibility actions stay on that grip. For a preview outside the list clip, use `buildWithGhost(_:)` or `buildLayered(_:layer:)` and supply the overlay origin with `watchGhostHost(_:listKey:)`. Set `.ghostClampToViewport()` to constrain the whole preview. Use `.cancelOutsideBoundsX(_:)` on `SortableState` to measure cancellation from the visible list edges.

Table dividers now trade width between the columns on either side. Double-click a divider to reset both widths. To keep the previous Swift behavior, use `TableView(...).pairedResize(false)`. A trailing divider or one next to a locked neighbor always resizes just its left column.

## 1. Theming with `Kit`

### Deriving a Full Theme from Three Colors (`Kit.fromPalette`)

`Kit.fromPalette` generates 50+ semantic color tokens (surfaces, elevation layers, borders, text hierarchy, focus rings, hover/press overlays, and success/warning/danger/info status bundles) from a single `PaletteSeed`, automatically checking contrast:

```swift
import Rune
import RuneKit

let kit = Kit.fromPalette(
    PaletteSeed(
        bg: Color.hex("#111318")!,
        fg: Color.hex("#f1f3f5")!,
        accent: Tok.accent(0, dark: true)
    ),
    focus: .accent // .blue, .accent, .ink, or .custom(Color)
)
```

For a neutral out-of-the-box theme that adapts to light/dark mode:

```swift
let kit = Kit.neutral(dark: cx.systemDark)
```

For OpenCode's curated developer themes and SVG icon library, add `.product(name: "OpenCodeTheme", package: "swift-rune")`.

### Token Groups on `Kit`

- **`kit.c`** (`Palette`)
  - Surfaces: `page`, `bgBase`, `bgDeep`, `layer01`..`layer04`, `surfaceBase`, `surfaceWeak`, `surfaceRaised`, `surfaceFloat`, `surfaceDisabled`, `bgAccent`, `bgContrast`, `bgInverse`
  - Text & Icons: `textBase`, `textMuted`, `textFaint`, `textInverse`, `textContrast`, `textAccent`, `iconBase`, `iconMuted`, `iconFaint`, `iconAccent`
  - Borders & Interactive: `borderMuted`, `borderBase`, `borderStrong`, `borderFocus`, `hover`, `pressed`, `scrim`
  - Semantic status bundles (`StateColors` with `.bg`, `.fg`, `.border`, `.icon`): `success`, `warning`, `danger`, `info`
- **`kit.ty`** (`KitTypography`) — `ui`, `uiMedium`, `uiCompact`, `body`, `bodyMedium`, `small`, `smallMedium`, `textSmall`, `textSmallMedium`, `textXsmall`, `textXsmallMedium`, `mono`, `caption()`
- **`kit.radius`** (`KitRadius`) — `xs`, `sm`, `md`, `lg`, `xl`
- **`kit.elevation`** (`KitElevation`) — `raised`, `floating`, `overlay`, `buttonNeutral`, `buttonContrast`, `knob`, `input`
- **`kit.motion`** (`KitMotion`) — `control`, `overlay`, `disclosure`

The three callout icons `KitIcons.calloutInfo`, `KitIcons.warning` and `KitIcons.circleCheck` follow the existing 32 entries in `KitIcons.allBuiltIn`. Use `KitIcons.info` for the original Swift information mark.

On native desktops, `kit.ty.mono` resolves to `ui-monospace` by default. This can change the measured width of code, diffs and numeric labels. If your layout needs the previous proportional metrics, `runtime.setFontFamilies("Inter", "Inter")` selects Inter for both slots. Explicit family overrides still apply, and the browser keeps its bundled IBM Plex Mono face.

---

## 2. Two Ergonomic APIs: Direct Helpers & Fluent Builders

Every core `RuneKit` component is usable either as a concise `kit.*` method or as a fluent builder ending in `.build(kit)`:

```swift
// 1. Concise helper
kit.button(key: "save", "Save", variant: .primary) { state, _ in
    state.save()
}

// 2. Fluent builder (with tooltips, shortcuts, icons, and visual states)
Button<AppState>(key: "save", "Save Changes")
    .variant(.primary)
    .size(.regular)
    .leadingIcon(KitIcons.check)
    .shortcut("mod+s")
    .help("Save the active document")
    .onPress { state, tx in
        state.save()
        tx.announce("Document saved")
    }
    .build(kit)
```

---

## 3. Buttons, Icon Buttons & Action Dispatching

### Variants & Sizes
- **`ButtonVariant`**: `.neutral`, `.primary`, `.accent`, `.outline`, `.ghost`, `.ghostMuted`, `.ghostFaint`, `.danger`, `.warning`, `.loading`
- **`ControlSize`**: `.mini`, `.small`/`.sm`, `.regular`/`.md`, `.large`/`.lg`, `.extraLarge`

### Icon Buttons

```swift
IconButton<AppState>(key: "copy", svg: KitIcons.copy)
    .variant(.ghost)
    .size(.sm)
    .label("Copy snippet")
    .shortcut("mod+c")
    .onPress { state, tx in
        tx.copyText(state.code)
    }
    .build(kit)
```

### Command / Action Dispatching (`ActionItem` & `ActionDispatcher`)

Define actions once and reuse them in toolbars, menus, and command palettes:

```swift
let dispatcher = ActionDispatcher<AppState>(items: [
    ActionItem(id: "new-file", title: "New File", shortcut: "mod+n") { $0.createFile() },
    ActionItem(id: "toggle-theme", title: "Toggle Theme", shortcut: "mod+shift+t") { $0.dark.toggle() },
])
```

---

## 4. Toggles, Selection Controls & Sliders

### Switch & Checkbox

```swift
col().gap(10)
    .child(
        kit.switchControl(key: "autosave", isOn: state.autoSave, label: "Auto-save") { s, on in
            s.autoSave = on
        }
    )
    .child(
        kit.checkbox(
            key: "select-all",
            checked: state.allSelected,
            indeterminate: state.someSelected,
            label: "Select all items"
        ) { s, checked in
            s.setAllSelected(checked)
        }
    )
```

### Radio Group, Segmented Control & Slider

- **`RadioGroup` + `RadioItem`**: Accessible single-choice groups with descriptions and invalid/disabled states.
- **`Segmented`**: Animated pill-sliding segmented control (`onPick { state, index, tx in ... }`).
- **`Slider`**: Drag and keyboard-adjustable range slider.
- **`ShortcutRecorder`**: Interactive key-chord recorder for user-customizable shortcuts.

---

## 5. Form Inputs, Fields & Comboboxes

### Single-Line & Multi-Line Text Inputs

```swift
col().gap(14)
    .child(
        kit.field(
            label: "Project Name",
            description: "Used as the SwiftPM package name.",
            error: state.nameError,
            control: kit.textInputField(
                key: "project-name",
                \AppState.projectName,
                placeholder: "MyAwesomeApp",
                leadingIcon: KitIcons.folder,
                invalid: state.nameError != nil,
                onSubmit: { s, _, _ in s.submit() }
            )
        )
    )
    .child(
        kit.field(
            label: "Description",
            control: kit.textArea(
                key: "project-desc",
                \AppState.description,
                placeholder: "Describe your project...",
                minHeight: 96
            )
        )
    )
```

### Attaching a measured block to a line

Use `lineWidgetAuto(at:child:)` on a multiline `textInput` for a table, diagram or caption that changes height when the field wraps. The anchor is a UTF-8 byte offset in the model on a Unicode scalar boundary. The block sits below the visual line containing that byte and leaves the stored text, clipboard contents and undo history unchanged.

```swift
import Rune

struct Notes {
    var body = TextEdit("Overview\nDetails")
}

func noteField() -> El<Notes> {
    let caption: El<Notes> = text("Select a topic to see its details.").wrap(.wrap).p(8)
    return textInput(key: "notes", \Notes.body)
        .wFull()
        .lineWidgetAuto(at: 0, child: caption)
}
```

If the height comes from the model, pass `.fixed(points)` or `.auto` to `lineWidgetWithHeight(at:height:child:)`. The existing `lineWidget(at:height:child:)` still takes a fixed height in points. Secure and single-line inputs ignore both forms.

A plain click action in a line widget leaves the active editor ready for typing. Use `.focusable()` or `.focusOnPress()` when the action needs keyboard focus. See [measured widget tests](../Tests/RuneTests/AutoLineWidgetTests.swift).

### Searchable Combobox & Select (Overlay Layer Pattern)

Overlays such as `Combobox`, `Select`, `Menu`, and `Dialog` take an `inout [El<State>]` overlay layer array so their popups render above all clipped containers and scroll views at the root of your window:

```swift
func myView(_ state: AppState, _ cx: inout Cx<AppState>) -> El<AppState> {
    var overlays: [El<AppState>] = []

    let picker = Combobox<AppState>("lang", state: \AppState.langCombo, options: languageItems)
        .label("Language")
        .current(state.selectedLang)
        .placeholder("Select language...")
        .searchPlaceholder("Filter languages...")
        .onChoose { s, id, _ in s.selectedLang = id }
        .build(state, kit: kit, layer: &overlays, cx: cx)

    var root: El<AppState> = col()
        .sizeFull()
        .bg(kit.c.page)
        .child(picker)

    // Attach collected overlays last so they paint above everything
    for overlay in overlays {
        root = root.child(overlay)
    }
    return root
}
```

### Calendar ranges and localized fields

Use `DatePickerState.newRange()` for an empty two-pick calendar or supply a `DateRange` to start with a selection. The first pick marks the anchor. Hover and arrow keys preview the other endpoint. A second pick commits in chronological order. Escape restores the previous selection.

```swift
struct Stay {
    var dates = DatePickerState.forMonthRange(2026, 4)
    var reservation: DateRange?
}

func calendar(_ state: Stay, kit: Kit) -> El<Stay> {
    let labels = DateLabels()
        .monthTitlePattern("{month_short} {year}")
        .dayLabelPattern("{weekday} {day} {month} {year}")
    return DatePicker<Stay>(state.dates, \.dates)
        .key("stay").labels(labels)
        .onSelectRange { $0.reservation = $1 }
        .build(kit)
}
```

The same `DateLabels` value works with `DateField`, `TimeField` and `DateTimeField`. Supply `.months(_:)`, `.weekdaysFull(_:)` or `.chooseDate(_:)` to localize controls and screen reader labels. A nonblank accessibility name supplied by a custom slot takes precedence over its default label.

### Number pads and wheel pickers

Store each wheel's position in your model so dragging, keyboard stepping and snapping share a selection. Use `onChange` for the settled selection and `onLiveChange` for a preview. A pad's `onComplete` fires when the entry reaches its maximum length. `onSubmit` handles the action key separately.

```swift
import Rune
import RuneKit

struct Booking {
    var pin = ""
    var completed = ""
    var duration = 15
    var wheel = WheelPickerState.at(0)
    var date = DateWheelState(DateValue(2026, 4, 15)!)
    var time = TimeWheelState(.hm(9, 30)!)
}

func booking(_ s: Booking, _ kit: Kit) -> El<Booking> {
    let items = [15, 30, 45, 60].map { WheelOption($0, "\($0) min") }
    let dates = DateValue(2026, 1, 1)!...DateValue(2030, 12, 31)!
    return col()
        .child(NumberPad.bind(s.pin, \Booking.pin).key("pin").maxLen(4)
            .action(label: "Done")
            .onComplete { state, value, _ in state.completed = value }
            .build(kit))
        .child(WheelPicker(s.wheel, items, \Booking.wheel).key("duration")
            .label("Duration").value(s.duration).width(120).looping()
            .onChange { state, value in state.duration = value }.build(kit))
        .child(DateWheel(s.date, \Booking.date).key("day")
            .order(.mdy).range(dates).build(kit))
        .child(TimeWheel(s.time, \Booking.time).key("time")
            .hour12().minuteStep(15).minuteRollover().build(kit))
}
```

Read `date.value` and `time.value` for the selected civil values. Wheels settle immediately by default. With `.momentumPoll()`, call the corresponding state’s `poll` method with frame time in seconds and the transaction on each requested frame. Apply the returned index or civil value when it settles.

---

## 6. Containers, Disclosures, Lists & Feedback

```swift
kit.card(
    key: "status-card",
    padding: 16,
    col()
        .gap(12)
        .child(
            row().wFull().itemsCenter().justifyBetween()
                .child(text("Build Pipeline").font(kit.ty.uiMedium).color(kit.c.textBase))
                .child(kit.badge("Healthy", tone: .success))
        )
        .child(kit.progress(key: "build-progress", fraction: state.progress))
        .child(kit.divider())
        .child(
            kit.accordion(
                key: "details",
                items: [
                    AccordionItem(id: "logs", title: "Build Output") {
                        text(state.lastLog).font(kit.ty.mono).color(kit.c.textMuted)
                    }
                ],
                expanded: state.expandedSections
            ) { s, id, open in
                if open { s.expandedSections.insert(id) } else { s.expandedSections.remove(id) }
            }
        )
)
```

Also included:
- **`kit.list(key:items:)`** & **`kit.listItem(key:title:subtitle:leading:trailing:selected:onClick:)`**
- **`kit.progressCircle(key:fraction:diameter:strokeWidth:)`**
- **`kit.spinner(key:size:)`**, **`RadarSpinner`**, **`RingLoader`**
- **`RollingText`** (animated odometer digit transitions)

---

For keyboard interaction, an `AccordionSection` uses the desktop default of Space to activate. Add `.pressOnReturn()` to a section to accept Return as well. `cx.pressOnReturn()` enables it across a view. Both the styled accordion and `Headless.Disclosure` expose the expanded state on the trigger and mount the content region only when open.

### Loading earlier rows while scrolling

Use `.onNearTop(120)` on a vertical viewport to request earlier messages when fewer than 120 points remain above the viewport. It reports once after layout and then whenever the offset crosses the threshold. At exactly 120 points it reports `false`. To record a crossing without rebuilding the view, use `.onNearTopIf(120)` and return `false` from the callback.

Retained timeline scrolling can reuse a painted window while the threshold results stay unchanged and a bottom-sticking viewport is detached from the bottom. Crossing a threshold returns to the normal frame path so observers get the new state. A read-only `drawnRectInto` binding follows the presented row, while an active subscriber can require a fresh paint. The standard scroll-view bar keeps its post-scroll hold and fade even when smooth mouse-wheel motion uses the retained window. See [threshold reports](../Tests/RuneTests/NearTopObserverTests.swift) and [retained timeline tests](../Tests/RuneTests/RetainedTimelinePoseTests.swift).

When closing a disclosure with `tx.keepOnScreen(headerKey)`, a viewport configured with `stickBottom` resumes following the tail if the closing content leaves no room below the header. A reader who scrolls up during the collapse stays detached until they scroll to the end. See [fold and scrolling tests](../Tests/RuneTests/KeepFoldEndTests.swift).

### Reusing virtual row keys

A newly opened, unpinned virtual list with scroll anchoring starts with visible rows and a small guard, then mounts the remaining overscan across later frames. Use the visible range for navigation since the number of mounted rows can change even while the viewport stands still.

If a model builds a row ID in temporary storage, `virtualRowsKeyWith(count:estimatedRowHeight:keyUTF8:build:)` lets the model pass a UTF-8 buffer directly to the key callback. Call the supplied emitter once, while that storage is valid. The runtime can compare an unchanged ID without making a temporary string. The `key:` variant accepts an emitted Swift string. Pass `byteExactKeys: true` when distinct UTF-8 spellings must identify different rows. See [key emitters](../Sources/Rune/El/VirtualKeyEmitter.swift) and [move and append examples](../Tests/RuneTests/VirtualRowsKeyWithTests.swift).

## 7. Menus, Popovers, Tooltips, Dialogs & Toasts

### Context & Dropdown Menus

```swift
Menu<AppState>("file-menu")
    .trigger(kit.button(key: "menu-btn", "Actions") { s, _ in s.menuOpen.toggle() })
    .open(state.menuOpen)
    .item(MenuItem("Duplicate").shortcut("mod+d").onSelect { $0.duplicate() })
    .separator()
    .item(MenuItem("Delete").danger().onSelect { $0.deleteSelected() })
    .onClose { $0.menuOpen = false }
    .build(kit: kit, layer: &overlays, cx: cx)
```

### Tooltips, Popovers, HoverCards & Scrims

```swift
kit.tooltip(
    key: "help-tip",
    text: "Refresh data (Cmd+R)",
    placement: .bottom,
    isVisible: cx.isHovered("refresh-btn"),
    trigger: kit.iconButton(key: "refresh-btn", svg: KitIcons.search, label: "Refresh") { s, _ in
        s.refresh()
    }
)
```

- **`kit.popover(key:isOpen:placement:trigger:content:)`** and **`kit.hoverCard(...)`**
- **`Dialog`** + **`kit.scrim(key:onDismiss:)`** for modal confirmation sheets
- **`ToastStack`** for stacked animated transient notifications

---

## 8. Desktop App Shell (`Sidebar`, `PaneGroup`, `TabStrip`, `StatusBar`)

Build full desktop studio/IDE layouts in a few lines:

```swift
col()
    .sizeFull()
    .bg(kit.c.page)
    .child(
        row()
            .wFull()
            .grow(1)
            .minH(0)
            .child(
                kit.sidebar(
                    key: "explorer",
                    pane: state.sidebarPane,
                    title: "EXPLORER",
                    content: fileTreeView,
                    onToggle: { $0.sidebarPane.toggle() }
                )
            )
            .child(
                el().grow(1).minW(0).hFull().child(
                    kit.paneGroup(
                        key: "editor-tabs",
                        group: state.tabs,
                        onSelectTab: { s, id in s.tabs.select(tabID: id) },
                        onCloseTab: { s, id in s.tabs.close(tabID: id) }
                    ) { doc in
                        renderDocument(doc)
                    }
                )
            )
    )
    .child(
        kit.statusBar(
            leading: text("main · UTF-8").font(kit.ty.small).color(kit.c.textMuted),
            trailing: kit.badge("Swift 6.4", tone: .accent)
        )
    )
```

### Sizing a horizontal tab strip

Pass the full strip width to `.viewportWidth(...)`. It accounts for the Swift shell’s six-point inset on each side. If you already measured the space inside those insets, keep using `.availableWidth(...)`. For example, `.viewportWidth(420)` gives the tabs the same space as `.availableWidth(408)`.

With `.overflow(.scroll())`, unpinned tabs now fit the title, status and close button within a 28–224 point range. Add `.tabMinWidth(224)` for the previous fixed width. Pinned tabs have a separate `.pinnedTabWidth(...)` setting. Use `.helpWhenTruncated(false)` to suppress automatic help on shortened titles.

### Using a custom sidebar body

`Sidebar.body` gives the space between the header and footer to a view with its own scrolling, such as a tree. Apply horizontal insets directly to that view when needed. The last call to `.body`, `.virtualRows` or an item builder selects the content mode. Use `.section(SidebarSection(...))` for sticky headers. The Swift overload that accepts an already built section preserves the original list key and spacing.

```swift
import Rune
import RuneKit

struct Workspace {
    var pane = PaneState(width: 240)
    var files = TreeModel<String>(key: "files")
}

func workspace(_ state: Workspace, kit: Kit) -> El<Workspace> {
    let tree = Tree<Workspace, String>(\.files, label: { $0 }).name("Files")
    let sidebar = Sidebar<Workspace>()
        .header(text("Explorer").font(kit.ty.uiMedium))
        .body(tree.build(state, kit: kit))
        .build(kit)
    return SplitView<Workspace> { _ in text("Open a file") }
        .sidebar(\.pane, current: state.pane) { _ in sidebar }
        .toolbar(Toolbar<Workspace>(title: "Workspace"))
        .build(state, kit: kit)
}
```

`Toolbar` accepts repeated `.leading` and `.trailing` calls. In a narrow window, the leading title keeps a minimum width and trailing actions shrink, then clip. Use `toolbarHeight(kit)` when aligning adjacent controls to the text scale.

---

## 9. Rich Data & Developer Views

### Virtualized `Table` & `TreeView` / `FileTree`
- **`Table`**: Column-resizable, sortable, keyboard-navigable virtualized table supporting 100,000+ rows at 60–120 fps (`Sources/Examples/RuneKitTable`).
- **`TreeView` & `FileTree`**: Expandable hierarchical tree with keyboard navigation, selection, and lazy virtualization for 50,000+ nodes (`Sources/Examples/RuneKitTree`).

### OpenCode icon packs

`OpenCodeTheme` bundles 104 provider marks and 314 file and folder icons by default. To reduce a web build, enable the SwiftPM trait `OpenCodeSlimWebIcons`. It keeps 16 provider marks and the document, closed-folder and open-folder icons. Use name-based lookups in slim clients.

A full build can produce the two JSON strings with `OpenCodeProviderIcons.exportExtraJSON()` and `OpenCodeFileIcons.exportExtraJSON()`. Deliver them with your app assets and install each one when it arrives.

```swift
import OpenCodeTheme

func loadIconPacks(providers: String, files: String) throws {
    try OpenCodeTheme.registerProviderIconsJSON(providers)
    try OpenCodeTheme.registerFileIconsJSON(files)
}

let sourceIcon = OpenCodeFileIcons.file("src/main.rs")
let providerIcon = OpenCodeProviderIcons.named("minimax-cn") ?? OpenCodeProviderIcons.fallback
```

Each call validates its entire pack before publishing it, preserves existing icons, and returns the number of added icons. Repeating a successful registration returns zero. Invalid inputs throw `IconPackError`. Each registry accepts up to 1,024 dynamic marks with a 2 MiB budget. File packs may add up to 2,048 mappings. SVG bodies are limited to 64 KiB and names to 128 UTF-8 bytes.

### Streaming `Markdown`

`Markdown` parses CommonMark and GitHub-style tables, task lists and strikethroughs. `MarkdownSource` can reuse parsed blocks and the renderer can retain settled chunks while new text arrives. `.inlineCodePad` on `MarkdownStyle` changes the horizontal room around code without enlarging the line or shifting list markers.

Give each stream a stable key before rendering. For example, `Markdown(reply).key("reply-42").streaming(receiving).justify().render(style)` preserves the last paragraph’s line breaks when `receiving` becomes `false`. A key supplied to `Markdown.forStream` or `.blockKeys` also identifies a stream. A key attached to the resulting `El` only controls element identity.

Use `.fenceRenderer("sql")` on a document to display that language with a custom `El<Void>`. The closure receives the fence contents and a `FenceContext` with the available width, style and stream state. A closure that returns `nil` displays the source. To share renderers across documents, build a `MarkdownRenderers` value and pass it to `.renderers`. For a renderer that loads later, install a placeholder with `installFencePlaceholder` and call `installFence` when ready. The runtime refreshes affected windows on installation and removal. Local overrides take precedence over global registrations.

Task checkboxes are read-only until you attach `.onTask`. It receives the state, block key, UTF-8 byte offset of the opening `[`, and next checked value. Update your source at that marker. Use `.onTaskTx` to also receive the press transaction. Installing either handler replaces the previous one.

Use `.tableHeaderFill(_:)` on the style to change a table’s header background independently of the text color and border.

Frames supplied through `.codeFrame`, `.diffFrame`, `.imageFrame` or `.diagramFrame` keep their own keys inside the document’s stable block keys. Give a custom frame a key when another element needs to address it, for example to restore focus after replacing a fenced block.

Use `.onInlineText` to add spans, highlights or inline children. Ranges use UTF-8 offsets. Restrict replacements to `plainRuns()` to leave existing links and code intact. Supply `.onInlineTextKey` when a decoration depends on state outside the Markdown text.

A closure passed to `.onLink`, `.onLinkSecondary` or `.onLinkHover` can capture state. Set the corresponding `.onLinkKey`, `.onLinkSecondaryKey` or `.onLinkHoverKey` to a value that changes with those captures. Omitting the key rebuilds the affected chunks so the closure stays current. For a noncapturing function, the `pure:` overload allows reuse without an explicit key.

`.linkStyle` accepts the original `MarkdownLinkStyle` or a `(TextSpan, LinkPaint)` pair. The pair sets typography and the resting background independently of hover paint. `.linkRing` draws inside a link background and the label keeps its nested emphasis and code. A visual style alone creates no keyboard stop.

Use `.linkTargets` to allow destinations and `.linkPill` to turn selected links into capsules. The capsule can include an image and retains the original label for accessibility and copying. `.linkPillKey`, `.linkHelpKey` and `.linkFaviconKey` let the renderer reuse only the results whose inputs stay fixed.

Call `.autolinkCode()` to recognize complete HTTP and HTTPS URLs inside inline code. This option is off by default and works independently of `.autolink` for prose. The URL keeps its code styling and uses the document’s link handlers and target policy. Existing Markdown links retain their own destination. Fenced code and shell placeholders stay literal. See the [keyboard, pointer and copy tests](../Tests/RuneKitTests/MarkdownCodeAutolinkInteractionTests.swift).

The named HTML references are generated from Python’s standard `html.entities.html5` table. Run `python3 scripts/generate-markdown-entities.py --check` to compare the checked-in source with the pinned digest, or omit `--check` to regenerate the table.

### Rendering large Markdown tables

`tablePlan(_:style:)` returns an immutable snapshot for a top-level table at a zero-based block index. Other blocks return `nil`. A plan measures the columns once so that header and body cells align even when built separately. Recreate the plan when the source, available width, style or handlers change. For documents with handlers that use your model, call `tablePlan(_:style:for:)` with your state type or create the plan on a typed `MarkdownView`.

```swift
import Rune
import RuneKit

func virtualTable(_ plan: TablePlan<Void>) -> El<Void> {
    let rows: El<Void> = col().key("rows").growth().virtualRows(
        plan.bodyRowCount + 1, 36,
        key: { _, index in plan.rowKey(index) },
        build: { _, index in
            index == 0 ? plan.renderHeader() : plan.renderBodyRow(index - 1)
        }
    )
    return col().scrollXY().child(plan.wrapRows(rows))
}
```

Give the outer scroll view a bounded size. With `.scrollWide()` a single two-axis viewport keeps the header and all rows aligned. `estimateRowHeight(_:width:)` accepts a zero-based body row. Mounted rows use their measured heights. `wrapRows(_:)` groups the table for selection, so `.copySource(true)` can copy the original Markdown when the entire table is selected. A partial selection still copies displayed cells. See [MarkdownTablePlanTests](../Tests/RuneKitTests/MarkdownTablePlanTests.swift).

For up to 32 body rows, column sizing measures the whole table. A longer, finished table measures the header, the first 24 body rows and up to eight additional rows per column, chosen by cell length in UTF-8 bytes. That sample estimates widths, so a cell with fewer but visually wider characters can still wrap. A streaming table measures all settled rows.

### Syntax Highlighting (`Kit.syntax` / `RuneHighlights`)
Zero-dependency multi-language syntax highlighter supporting 100+ languages with automatic filename, shebang, and content detection.

### Code editing and folding

Bind [CodeEditor](../Sources/RuneKit/CodeEditor.swift) to your document’s `TextEdit`. Fold ranges use zero-based source lines and include both endpoints. The sample keeps the header visible when the function is collapsed.

```swift
import Rune
import RuneKit

struct Script {
    var edit = TextEdit("func greet() {\n    print(\"Hello\")\n}")
    var folds: [FoldRange] = [.expanded(0, 2)]
    var lastSubmitted: String?
    let layout = CodeLayoutHandle()
}

func scriptEditor(_ script: Script, _ cx: Cx<Script>) -> El<Script> {
    CodeEditor<Script>(script.edit)
        .label("Script")
        .language("swift")
        .wrap(true)
        .onEdit(\.edit)
        .folds(script.folds)
        .onFoldToggle { state, line, _ in
            toggleFold(&state.folds, startLine: line)
        }
        .layoutHandle(script.layout)
        .onSubmit { state, _ in state.lastSubmitted = state.edit.text }
        .build(cx.kit(), cx: cx)
}
```

Return indents a new line. Command-Return on Apple platforms or Ctrl-Enter elsewhere submits the editable buffer once per press. An `onKey` handler can consume a key first. Use `readOnly(true)` for selectable code with editing and submission disabled.

Keep the [layout handle](../Sources/RuneKit/CodeEditorAnchor.swift) across renders. After layout, `script.layout.readAnchor()` returns the source position at the scroll offset. Save it before changing wraps or folds, then use `scrollYForAnchor(_:)` after the next layout to recover the corresponding vertical offset. The [fold tests](../Tests/RuneKitTests/CodeSurfaceTests.swift) show how to restore the anchor. If a [parent handles scrolling](../Tests/RuneKitTests/EditorGeometryTests.swift), pass `.internalScroll(false)` and use `readAnchorAt(_:)` with the parent’s offset.

### Mermaid diagrams (`Kit.mermaid` / `RuneMermaid`)
Renders 17 Mermaid diagram families (flowchart, sequence, state, class, ER, pie, gantt, timeline, journey, gitGraph, mindmap, quadrant, xychart, sankey, block, C4, requirement) as vector graphics. Native apps parse diagrams in Swift.

An open Mermaid fence in a streaming document keeps its last successful drawing when an appended line cannot yet be rendered. The diagram updates when the source becomes renderable again. Replacing the source or closing the fence restores normal error handling. Direct callers can use `RuneMermaid.tryRenderStreamingFence` with a stable `FenceId`, inspect the returned drawing’s `held` flag and call `RuneMermaid.forgetFence` when the fence closes. See [MarkdownMermaidFenceTests](../Tests/RuneKitTests/MarkdownMermaidFenceTests.swift).

Browser builds made with `scripts/build-web.sh` load `mermaid.wasm` on the first recognized diagram. Deploy the generated guest and license with the app. To serve it from another location, call `KitMermaid.setWebMermaidURL("/assets/mermaid.wasm")` before the first diagram. While the parser loads, Markdown can display the fenced source. The host wakes on completion, and both the search index and diagram caches refresh when the parser becomes available. After a failed download, setting a different URL enables a retry. See the [guest build instructions](../scripts/mermaid/README.md) to verify or rebuild the pinned guest.

### Code Diff Viewer (`FileDiff` / `diffView`)
Unified and side-by-side split diffs with syntax highlighting, collapsible context hunks (`fold(context:)`), line selection, and copy support (`Sources/Examples/RuneKitDiff`). Use `.onVisibleRows` for range changes, including resize, and `.onScrollOffset` for continuous position updates.

When you change `DiffState.mode`, `visibleRows` still starts at the same row key if that key survives the switch. With file headers hidden, `visibleRows` and `trimChunksToVisible()` count only displayed rows. A diff can cache the other mode’s layout up to 64 MiB. Use `state.clearAltLayout()` to release that layout and keep the current view and syntax highlighting. Both `trimChunksToVisible()` and `rest()` also release the alternate layout. See [mode switching and cache tests](../Tests/RuneKitTests/DiffLayoutCacheTests.swift).

### Structured notes

`Note(source).key("release").build(kit)` turns Markdown fences into fact lists, comparison panels, step summaries, change-size legends and titled code blocks. A fact keeps its row identity while its value changes. Steps count `built`, `done`, `shipped` and `merged` as complete. Use `kit.note(source, key: "release")` or `Note(source).key("release").compact().build(kit)` for the earlier Swift presentation with prefixed row keys, syntax highlighting and a combined additions/deletions bar.

### Named visual effects

Register a decorator at startup and reuse its name when building controls. The mark refers to an effect registered with the renderer.

```swift
RuneKit.Fx.install("selection") { $0.effect(301).effectBleed(4) }
let selected = RuneKit.Fx.named("selection").apply(row)
```

`Fx.named` resolves its name each time `apply` runs. Removing it with `Fx.uninstall` leaves the element unchanged. An `FxClient` per window can wake the view when the registry changes. Use `then` to compose decorators in order or conform to `FxModifier` for a generic element transformation. Files importing both effects libraries can spell `RuneKit.Fx` for these decorators and `RuneFX.Fx` for the shader enum.

### Chart labels

A `LineChart` measures its plot after the y-axis takes its share of the width. It shows up to 12 x-axis labels by default and thins them to prevent overlap. Set `.maxXLabels(4)` to lower the cap or `.maxXLabels(0)` to hide the entire strip. Hover and accessibility keep the original label for every point. Give each visible chart its own key.

### Timeline and media comparison

`Timeline<State>` binds to a `TimelineState` key path. It renders the visible tracks and clips, with frame-based seeking, keyboard navigation, and drag validation. Use `.onTransaction` to capture an edit for undo. `TimelineDefaults` publishes the initial frame rate, zoom limits, snapping threshold and track geometry for custom controls.

`MediaViewer<State>` binds to `MediaViewerState` and takes a primary element. Pass a second element with `.secondary(...)` to compare frames. Annotations use normalized image coordinates so they survive resizes. Use `.ghostFrame(_:opacity:content:)` to overlay a neighboring frame.

### Image and document previews

`Preview` uses `ImageZoom` to fit, pan and zoom an image. `PreviewFrame` hosts arbitrary content. Both provide a floating control bar, optional `.leading` and `.trailing` accessories, and `.barFill` for a custom background. A frame adds zoom buttons and keyboard shortcuts when you provide `.zoom(_:onZoomOut:onFit:onZoomIn:)`. The `.onKey` handler gets the first chance to consume a key.

```swift
import Rune
import RuneKit

struct Document {
    var open = true
    var percent = 100
}

func preview(_ state: Document, content: El<Document>, kit: Kit) -> El<Document> {
    PreviewFrame(content)
        .zoom("\(state.percent)%",
              onZoomOut: { s, _ in s.percent = max(25, s.percent - 25) },
              onFit: { s, _ in s.percent = 100 },
              onZoomIn: { s, _ in s.percent = min(400, s.percent + 25) })
        .onClose { s, _ in s.open = false }
        .build(kit)
}
```

Build the content for the selected zoom level and mount the frame while `open` is true.

---

### Editable node graphs

Create nodes and ports once in model state. Port names identify endpoints within a node. Matching data types permit connections in either drag direction. `connect` returns a typed error for an invalid request. The graph tracks selection, the camera and edits. Use `onChange` to record edits or `connectionValidator` to apply application-specific rules.

```swift
import Rune
import RuneKit

struct Pipeline {
    var graph = NodeGraphState().withSnapGrid(16)
    var changes: [NodeGraphChange] = []

    init() {
        graph.addNode(GraphNode("src", "Source", Vec2(-200, -40))
            .port(.output("out", "Image").dataType("image")))
        graph.addNode(GraphNode("dst", "Preview", Vec2(80, -40))
            .port(.input("in", "Image").dataType("image")))
        _ = graph.connect(.init("src", "out"), .init("dst", "in"))
    }
}

func editor(_ s: Pipeline, viewport: Vec2, kit: Kit) -> El<Pipeline> {
    NodeGraph(\Pipeline.graph).key("graph").label("Pipeline")
        .grid(.lines(spacing: 32))
        .onChange { app, event, _ in app.changes.append(event) }
        .build(s.graph, viewport: viewport, kit)
}
```

For a custom infinite canvas, start with `ZoomPan.unbounded()`. Measure it with `.unbounded(viewport)` when the viewport changes. Use `screenToWorld` for picking, `worldToScreen` for overlay placement and `zoomAt(_:at:tx:)` to keep the world point under the pointer steady.

### Streaming ANSI logs

Keep the parser in model state and use `pushBytes` for each chunk. It preserves split UTF-8 sequences and incomplete escape codes. Call `finish()` at end of stream. `LogView` builds visible rows from the model. Use `AnsiLogView` for a snapshot.

```swift
import Rune
import RuneKit

struct BuildOutput {
    var log = AnsiLog(maxLines: 10_000).overwriteCR(true)
}

func output(_ s: BuildOutput, _ kit: Kit) -> El<BuildOutput> {
    LogView(\BuildOutput.log).label("Build output")
        .stickBottom().lineNumbers().wrap().rows(12)
        .searchQuery("warning").build(s, kit).key("build")
}
```

## Explore Interactive Examples

```bash
swift run rune-kit-gallery      # Interactive gallery of all RuneKit components
swift run rune-settings         # Theme, accent, and motion settings panel
swift run rune-kit-shell        # Multi-pane desktop shell
swift run rune-kit-table        # Virtualized 100k-row table
swift run rune-kit-tree         # Virtualized file tree
swift run rune-kit-diff         # Unified/split code diff viewer
swift run rune-kit-rich-editor  # Rich text editor
```

For a complete standalone SwiftPM consumer app using `Rune`, `RuneKit`, and `RuneMotion`, inspect [`examples/SparkStudio`](../examples/SparkStudio).

### Text editing and floating controls

A multiline `TextArea` still submits on Return by default. Call `returnInsertsNewline()` for a document editor. The rich editor example uses this setting on its eleven-row input. The same rule applies to `RuneHeadless` fields.

Use `Select.boundary("pane")` to confine the list to a keyed pane. A placement change preserves that boundary, including when the trigger and list are built separately. An empty key clears it. A missing pane falls back to the window. Use `maxHeight(340)` for a taller list, or pass zero to restore the cap derived from the theme’s row height. `help("Choose a theme")` describes the trigger. `Popover` and `HoverCard` also accept a boundary.

`Dialog.headerAction(_:)` and `headerActions(_:)` append controls in order beside the close button. A movable dialog keeps the drag gesture on the title area. Hidden headers omit their controls.

`cx.kit()` follows the system’s preferred 12-hour or 24-hour clock. Set `kit.withHourCycle(.h24)` to force 24-hour display in a subtree, or override individual time controls with their `hourCycle` builder.

### Building a smaller control library

Select the `RuneKitCoreOnly` SwiftPM trait to omit the studio widgets from both `RuneKit` and `RuneKitCore`. The standard controls, theme tokens and `RuneHeadless` state machines remain available. For example, this builds the base library with charts.

```sh
swift build --target RuneKitCore --traits RuneKitCoreOnly,RuneKitChart
```

In a dependency declaration, add `traits: [.defaults, "RuneKitCoreOnly", "RuneKitChart"]` to `.package(...)`. SwiftPM combines traits requested by all clients of the package. Use `RuneKitStudio` to bring all studio controls into a reduced build.

| Trait | Adds | Also enables |
| --- | --- | --- |
| `RuneKitAnsiLog` | ANSI log views | |
| `RuneKitChart` | Line and bar charts | |
| `RuneKitCodeEditor` | Editor and code view | |
| `RuneKitMediaViewer` | Media viewer | Timeline, zoom and pan |
| `RuneKitNodeGraph` | Node graph | Zoom and pan |
| `RuneKitNumberPad` | Numeric, date and time pads | |
| `RuneKitSortable` | Styled sortable lists | |
| `RuneKitSwipeRow` | Styled swipe rows | |
| `RuneKitTimeline` | Timeline | Zoom and pan |
| `RuneKitWheelPicker` | Wheel pickers | |
| `RuneKitZoomPan` | Zoomable Canvas control | |

Run `python3 scripts/test-kit-traits.py` to compile the library and verify the public symbols available in five build configurations. Use the default configuration for the full example gallery and package-wide test suite, which exercise every widget.
