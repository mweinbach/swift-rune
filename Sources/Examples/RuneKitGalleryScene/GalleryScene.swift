import Foundation
import OpenCodeTheme
import Rune
import RuneKit
import RuneKnobs
import RuneRegister

/// Empty `Sendable` payload for file-tree nodes (mirrors Rust `FileNode<()>`).
public struct EmptyFileData: Sendable, Equatable, Hashable {
    public init() {}
}

/// Thread-safe box to pass `Waker` from `App.setup` to `GalleryState.images` on first poll.
private final class GalleryWakerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var waker: Waker?
    private var delivered = false

    func store(_ w: Waker) {
        lock.lock()
        waker = w
        delivered = false
        lock.unlock()
    }

    func takeOnce() -> Waker? {
        lock.lock()
        defer { lock.unlock() }
        guard !delivered, let w = waker else { return nil }
        delivered = true
        return w
    }
}

/// Shared mutable state for the RuneKit gallery (`examples/kit-gallery`).
public struct GalleryState: Sendable {
    public var story: String = "index"
    /// Toggled things by key (switches, checkboxes, expanded items).
    public var on: Set<String> = []
    /// Picked values by group key (radio groups, selects, segmented controls, tabs).
    public var pick: [String: String] = [:]
    /// Numeric values by key (sliders).
    public var values: [String: Float] = [:]
    /// Live tuning for the active story.
    public var knobs = Knobs()
    /// The open overlay, by key.
    public var open: String? = nil
    /// Context menu anchor from a story's `onSecondaryPress`.
    public var menuAt: PointerPress? = nil
    /// Link popover state (`url`, `[left, top, width, height]`) from `Tx.linkRect`.
    public var linkPopover: (url: String, rect: [Float])? = nil
    /// Link hover preview state (`url`, `[left, top, width, height]`) from `Markdown.onLinkHover`.
    public var linkHover: (url: String, rect: [Float])? = nil
    public var edits: [TextEdit] = Array(repeating: TextEdit(), count: 12)
    /// Static read-only display edit backing placeholder-only input stories.
    public var dummyEdit: TextEdit = TextEdit()
    public var readOnlyEdits: [TextEdit] = [
        TextEdit("https://api.example.com/v1/workspaces/rune"),
        TextEdit("fn preview(input: &str) -> usize {\n    // Move with arrows, Shift+arrows, Home/End, or word steps.\n    input.lines().count()\n}"),
    ]
    public var nowrapCode: TextEdit = TextEdit(galleryNowrapCode)
    public var alignYEdits: [TextEdit] = [
        TextEdit("Vertically centred single-line text"),
        TextEdit(""),
        TextEdit("Bottom-aligned (Align::End)"),
        TextEdit("Default top-aligned (Align::Start)"),
    ]
    public var keyPreviewEdit: TextEdit = TextEdit("")
    public var fieldMenuEdit: TextEdit = TextEdit("Select text, right-click or press Shift+F10")
    public var fieldMenu: FieldMenuRequest? = nil
    public var fieldMenuLast: String? = nil
    public var popupMenu: PopupMenuRequest? = nil
    public var popupMenuLast: String? = nil
    public var popupMenuTheme: String = "system"
    public var focusCaretEdit: TextEdit = TextEdit(galleryFocusCaretSample())
    public var ariaComboEdit: TextEdit = TextEdit("Ap")
    /// The scrubbable X / Y / Z number field story's values (`rune-number-field--scrub`).
    public var scrubXyz: [NumberFieldState] = [
        NumberFieldState(12.5),
        NumberFieldState(-4.0),
        NumberFieldState(1.0),
    ]
    public var combo: ComboboxState = ComboboxState()
    public var comboAnimated: ComboboxState = ComboboxState()
    public var comboLocalized: ComboboxState = ComboboxState()
    public var hoverCopy: Bool = false
    /// The sidebar reorder story's state.
    public var reorder: GalleryReorderDemo = GalleryReorderDemo()
    /// The file tree story's files.
    public var files: TreeModel<FileNode<EmptyFileData>> = galleryInitialFiles()
    /// The scrollable tree story's files.
    public var scrollFiles: TreeModel<FileNode<EmptyFileData>> = galleryScrollFiles()
    /// The lazy-branches tree story's files and loaded folder ids.
    public var lazyFiles: TreeModel<FileNode<EmptyFileData>> = galleryLazyFiles()
    public var lazyLoaded: Set<String> = []
    /// The checkbox tree story's files and checked leaf ids.
    public var checkboxFiles: TreeModel<FileNode<EmptyFileData>> = galleryCheckboxFiles()
    public var checkboxChecked: Set<String> = galleryCheckboxChecked()
    /// Open tree context menu: (story key, row id, anchor point).
    public var treeMenu: (which: String, id: String, press: PointerPress)? = nil
    /// Last context-menu action picked in the tree story.
    public var treeAction: String? = nil
    /// The split-view story's sidebar and inspector panes.
    public var splitSidebar: PaneState = PaneState(width: 180).range(min: 120, max: 280)
    public var splitInspector: PaneState = PaneState(width: 170).range(min: 120, max: 260)
    /// The table options story's state, row count and open row context menu.
    public var table: TableState = galleryInitialTable()
    public var tableRows: Int = 16
    public var tableMenu: (which: String, id: String, press: PointerPress)? = nil
    /// The diff stories' state and most recent comment anchor.
    public var diff: DiffState = gallerySampleDiff()
    public var diffCustom: DiffState = galleryCustomDiff()
    public var diffScroll: DiffState = galleryScrollBarsDiff()
    public var diffComment: DiffLineRange? = nil
    /// The image decode story's cache and sample handles.
    public var images: GalleryImageDemo = GalleryImageDemo()
    public var neutral: Bool = false
    public var palette: Bool = false
    public var paletteBlack: Bool = false
    public var paletteWarm: Bool = false
    /// `--reduced-motion`: the runtime's reduced-motion mode.
    public var reduced: Bool = false
    /// Interactive explorer shell (enabled on web or with `--explorer`).
    public var explorer: Bool = false
    /// Live light/dark override for the explorer toolbar.
    public var appearance: GalleryExplorer.Appearance = .system
    /// Sidebar story search input state.
    public var search: TextEdit = TextEdit("")
    /// Whether the explorer sidebar is open.
    public var sidebarOpen: Bool = true

    public init(
        story: String = "index",
        neutral: Bool = false,
        palette: Bool = false,
        paletteBlack: Bool = false,
        paletteWarm: Bool = false,
        reduced: Bool = false
    ) {
        self.story = story
        self.neutral = neutral
        self.palette = palette
        self.paletteBlack = paletteBlack
        self.paletteWarm = paletteWarm
        self.reduced = reduced
    }

    public static func initFromArgs(_ args: [String] = CommandLine.arguments) -> GalleryState {
        var state = GalleryState()
        for i in args.indices {
            let arg = args[i]
            if arg == "--kit", i + 1 < args.count {
                let kind = args[i + 1].lowercased()
                if kind == "neutral" {
                    state.neutral = true
                } else if kind == "palette" {
                    state.palette = true
                    if i + 2 < args.count {
                        let variant = args[i + 2].lowercased()
                        if variant == "black" { state.paletteBlack = true }
                        if variant == "warm" { state.paletteWarm = true }
                    }
                }
            } else if arg == "--reduced-motion" {
                state.reduced = true
            } else if arg == "--explorer" {
                state.explorer = true
            }
        }
        #if os(WASI)
        state.explorer = true
        if let url = WebApp.currentURL() { GalleryExplorer.applyBrowserURL(url, to: &state) }
        #endif
        return state
    }

    public func isOn(_ key: String) -> Bool { on.contains(key) }
    public func `is`(_ key: String) -> Bool { on.contains(key) }

    public mutating func flip(_ key: String) {
        if on.contains(key) { on.remove(key) } else { on.insert(key) }
    }

    public func picked(_ group: String, _ defaultValue: String) -> String {
        pick[group] ?? defaultValue
    }

    public func value(_ key: String, default defaultValue: Float) -> Float {
        values[key] ?? defaultValue
    }

    public mutating func setValue(_ key: String, _ v: Float) {
        values[key] = v
    }

    public func isOpen(_ key: String) -> Bool { open == key }

    public mutating func toggleOpen(_ key: String) {
        open = (open == key) ? nil : key
    }
}

private func galleryInitialTable() -> TableState {
    var t = TableState().key("log-table").multiSelect(true)
    t.select("log-15")
    return t
}

/// The acme-web checkout Desktop's Files panel shows, `src/util` open on `format.ts`.
public func galleryInitialFiles() -> TreeModel<FileNode<EmptyFileData>> {
    let paths = [".git/HEAD", "src/util/format.ts", "src/money.ts", "src/index.ts", "package.json", "README.md"]
    var m = FileTreeBuilder().compactFolders(false).build(paths.map { ($0, EmptyFileData()) })
    m.expandTo("src/util/format.ts")
    m.select("src/util/format.ts")
    return m
}

/// A deeper checkout that overflows its viewport, for the scrollable tree and context-menu story.
public func galleryScrollFiles() -> TreeModel<FileNode<EmptyFileData>> {
    let paths = [
        "crates/rune/src/el.rs",
        "crates/rune/src/focus.rs",
        "crates/rune/src/runtime.rs",
        "crates/rune-kit/src/scroll_bar.rs",
        "crates/rune-kit/src/tree.rs",
        "crates/rune-kit/src/tree/meta.rs",
        "crates/rune-kit/src/tree/view.rs",
        "crates/rune-kit/src/overlays/menu.rs",
        "crates/rune-kit/src/overlays/popover.rs",
        "examples/kit-gallery/src/main.rs",
        "examples/kit-gallery/src/stories.rs",
        "themes/opencode/src/icons.rs",
        "themes/opencode/src/tree_icons.rs",
        "Cargo.toml",
        "CHANGELOG.md",
        "README.md",
    ]
    var m = FileTreeBuilder().key("scroll-files").build(paths.map { ($0, EmptyFileData()) })
    m.expandAll()
    m.select("crates/rune-kit/src/tree/view.rs")
    return m
}

/// A file tree with unloaded and empty folder branches for `rune-tree--lazy-branches`.
public func galleryLazyFiles() -> TreeModel<FileNode<EmptyFileData>> {
    func dir(_ name: String, _ path: String) -> FileNode<EmptyFileData> {
        FileNode(name: name, path: path, isDirectory: true, data: nil)
    }
    func file(_ name: String, _ path: String) -> FileNode<EmptyFileData> {
        FileNode(name: name, path: path, isDirectory: false, data: EmptyFileData())
    }
    var m = TreeModel<FileNode<EmptyFileData>>().key("lazy-files")
    m.insertBranch(parent: nil, id: "remote", data: dir("remote", "remote"))
    m.insertBranch(parent: nil, id: "empty", data: dir("empty", "empty"))
    m.insertBranch(parent: nil, id: "src", data: dir("src", "src"))
    m.insert(parent: "src", id: "src/main.rs", data: file("main.rs", "src/main.rs"))
    m.insert(parent: nil, id: "README.md", data: file("README.md", "README.md"))
    m.setExpanded("src", true)
    m.select("remote")
    return m
}

/// A file tree with tri-state checkboxes for `rune-tree--checkboxes`.
public func galleryCheckboxFiles() -> TreeModel<FileNode<EmptyFileData>> {
    let paths = [
        "src/app.rs",
        "src/tree.rs",
        "src/theme.rs",
        "tests/smoke.rs",
        "tests/a11y.rs",
        "docs/guide.md",
        "docs/api.md",
        "Cargo.toml",
        "README.md",
    ]
    var m = FileTreeBuilder()
        .key("checkbox-files")
        .compactFolders(false)
        .build(paths.map { ($0, EmptyFileData()) })
    m.setExpanded("src", true)
    m.setExpanded("tests", true)
    m.select("src")
    return m
}

/// Initial checked leaves for `rune-tree--checkboxes`: `src` is partly checked, `tests` is
/// checked, and `docs` is unchecked.
public func galleryCheckboxChecked() -> Set<String> {
    ["src/app.rs", "src/theme.rs", "tests/smoke.rs", "tests/a11y.rs", "Cargo.toml"]
}

public func resolveGalleryKit(_ s: GalleryState, dark: Bool, hotTheme: JsonTheme? = nil) -> Kit {
    if let hotTheme {
        return OpenCodeTheme.kit(from: hotTheme, dark: dark)
    }
    if s.palette {
        if dark {
            if s.paletteBlack {
                let seed = PaletteSeed(
                    bg: Color.hex("#000000")!,
                    fg: Color.hex("#ffffff")!,
                    accent: Color.hex("#ff2a2a")!
                )
                return Kit.fromPalette(seed, focus: .ink)
            }
            let seed = PaletteSeed(
                bg: Color.hex("#0a0a0a")!,
                fg: Color.hex("#ededed")!,
                accent: Color.hex("#e5484d")!
            )
            return Kit.fromPalette(seed)
        } else {
            if s.paletteWarm {
                let seed = PaletteSeed(
                    bg: Color.hex("#e8e4dc")!,
                    fg: Color.hex("#000000")!,
                    accent: Color.hex("#d81414")!
                )
                return Kit.fromPalette(seed, focus: .ink)
            }
            let seed = PaletteSeed(
                bg: Color.hex("#ffffff")!,
                fg: Color.hex("#171717")!,
                accent: Color.hex("#e5484d")!
            )
            return Kit.fromPalette(seed)
        }
    }
    if s.neutral {
        return Kit.neutral(dark: dark)
    }
    return OpenCodeTheme.kit(dark: dark)
}

public typealias GalleryStoryRenderer = @Sendable (GalleryState, Kit, inout [El<GalleryState>]) -> El<GalleryState>

/// All 191 upstream stories in exact `examples/kit-gallery/src/stories.rs` order.
public let galleryStories: [(id: String, render: GalleryStoryRenderer)] = [
    ("rune-combobox--searchable", comboboxSearchable),
    ("rune-combobox--animated-filter", comboboxAnimatedFilter),
    ("rune-combobox--localized", comboboxLocalized),
    ("ui-dialog--basic", dialogBasic),
    ("motion-focus-modal", motionFocusModal),
    ("motion-stagger-list", motionStaggerList),
    ("ui-button--playground", buttonPlayground),
    ("ui-button--variants", buttonVariants),
    ("ui-button--sizes", buttonSizes),
    ("ui-button--icon", buttonIcon),
    ("ui-button--all-states", buttonAllStates),
    ("rune-button--shortcuts", buttonShortcuts),
    ("rune-button--focus", buttonFocus),
    ("ui-icon-button--playground", iconButtonPlayground),
    ("ui-icon-button--variants", iconButtonVariants),
    ("ui-icon-button--sizes", iconButtonSizes),
    ("ui-icon-button--all-states", iconButtonAllStates),
    ("ui-switch--basic", switchBasic),
    ("ui-switch--appearances", switchAppearances),
    ("ui-switch--states", switchStates),
    ("ui-switch--hidden-label", switchHiddenLabel),
    ("rune-switch--web", switchWeb),
    ("ui-checkbox--basic", checkboxBasic),
    ("ui-checkbox--states", checkboxStates),
    ("ui-checkbox--custom-icon", checkboxCustomIcon),
    ("ui-checkbox--hidden-label", checkboxHiddenLabel),
    ("ui-radio--basic", radioBasic),
    ("ui-radio--controlled", radioControlled),
    ("ui-radio--states", radioStates),
    ("ui-radio--surfaces", radioSurfaces),
    ("ui-text-input--playground", textInputPlayground),
    ("ui-text-input--with-copy-button", textInputCopy),
    ("ui-text-input--controlled", textInputControlled),
    ("ui-text-input--appearances", textInputAppearances),
    ("ui-text-input--with-field", textInputWithField),
    ("ui-text-input--states", textInputStates),
    ("rune-text-input--hooks", textInputHooks),
    ("rune-text-input--read-only", textInputReadOnly),
    ("rune-text--caret-browsing", textCaretBrowsing),
    ("ui-textarea--playground", textareaPlayground),
    ("ui-textarea--controlled", textareaControlled),
    ("ui-textarea--with-field", textareaWithField),
    ("ui-textarea--states", textareaStates),
    ("rune-textarea--composer", textareaComposer),
    ("rune-textarea--code-keys", textareaCodeKeys),
    ("rune-textarea--focus-caret", textareaFocusCaret),
    ("ui-field--text-input-example", fieldTextInput),
    ("ui-field--text-input-direct-child", fieldDirectChild),
    ("ui-field--textarea-example", fieldTextarea),
    ("ui-field--invalid", fieldInvalid),
    ("rune-number-field--scrub", numberFieldScrub),
    ("ui-select--playground", selectPlayground),
    ("ui-select--grouped", selectGrouped),
    ("ui-select--invalid", selectInvalid),
    ("ui-select--disabled", selectDisabled),
    ("ui-select--with-field", selectWithField),
    ("rune-select--states", selectStates),
    ("rune-select--step-closed", selectStepClosed),
    ("components-popover--basic", popoverBasic),
    ("components-popover--controlled", popoverControlled),
    ("rune-popover--bounded", popoverBounded),
    ("rune-popover--wheel-outside", popoverWheelOutside),
    ("ui-menu--basic", menuBasic),
    ("ui-menu--appearances", menuAppearances),
    ("ui-menu--rich", menuRich),
    ("ui-menu--with-checkbox", menuCheckbox),
    ("ui-menu--with-radio", menuRadio),
    ("ui-menu--with-submenu", menuSubmenu),
    ("rune-menu--submenu-options", menuSubmenuOptions),
    ("rune-menu--submenu-small-window", menuSubmenuSmallWindow),
    ("rune-menu--field-menu-fallback", menuFieldMenuFallback),
    ("rune-menu--popup-menu-fallback", menuPopupMenuFallback),
    ("ui-tooltip--simple", tooltipSimple),
    ("ui-tooltip--with-keybind", tooltipKeybind),
    ("ui-tooltip--path", tooltipPath),
    ("ui-tooltip--title-description", tooltipTitleDescription),
    ("rune-tooltip--help-arrow", tooltipHelpArrow),
    ("components-hover-card--basic", hoverCardBasic),
    ("rune-hover-card--placements", hoverCardPlacements),
    ("rune-overlays--metrics", overlaysMetrics),
    ("rune-overlays--tx-callbacks", overlaysTxCallbacks),
    ("rune-focus--keyboard", focusKeyboard),
    ("rune-focus--key-preview", comboboxKeyPreview),
    ("ui-toast--all-examples", toastAll),
    ("components-card--normal", cardNormal),
    ("components-card--error", cardError),
    ("components-card--warning", cardWarning),
    ("components-card--success", cardSuccess),
    ("components-card--info", cardInfo),
    ("components-list--basic", listBasic),
    ("components-list--grouped", listGrouped),
    ("components-list--empty", listEmpty),
    ("components-list--with-add", listWithAdd),
    ("components-list--divider", listDivider),
    ("components-list--active-icon", listActiveIcon),
    ("components-list--no-search", listNoSearch),
    ("ui-accordion--basic", accordionBasic),
    ("ui-accordion--multiple", accordionMultiple),
    ("ui-accordion--non-collapsible", accordionSingle),
    ("components-collapsible--basic", collapsibleBasic),
    ("components-collapsible--ghost", collapsibleGhost),
    ("ui-badge--basic", badgeBasic),
    ("ui-badge--appearances", badgeAppearances),
    ("ui-badge--subtle", badgeSubtle),
    ("ui-badge--high-contrast", badgeHighContrast),
    ("ui-badge--accent", badgeAccent),
    ("ui-keybind--playground", keybindPlayground),
    ("ui-keybind--variants", keybindVariants),
    ("ui-keybind--multiple-keys", keybindMultiple),
    ("ui-keybind--all-examples", keybindAll),
    ("components-spinner--basic", spinnerBasic),
    ("components-spinner--sizes", spinnerSizes),
    ("ui-loader--basic", loaderBasic),
    ("ui-loader--sizes", loaderSizes),
    ("components-progress--basic", progressBasic),
    ("components-progress--no-label", progressNoLabel),
    ("components-progress--indeterminate", progressIndeterminate),
    ("ui-segmented-control--basic", segmentedBasic),
    ("ui-segmented-control--controlled", segmentedControlled),
    ("rune-segmented-control--rich", segmentedRich),
    ("rune-keybind--symbols", keybindSymbols),
    ("rune-keybind--keep-case", keybindKeepCase),
    ("rune-switch--sizes", switchSizes),
    ("rune-switch--flat", switchFlat),
    ("rune-metrics--themes", metricsThemes),
    ("rune-slider--basic", sliderBasic),
    ("rune-slider--sizes", sliderSizes),
    ("rune-slider--states", sliderStates),
    ("rune-a11y--aria-properties", a11yAriaProperties),
    ("rune-list--delegated-a11y", listDelegatedA11y),
    ("rune-scroll-view--thumb", scrollViewThumb),
    ("rune-rolling-text--basic", rollingTextBasic),
    ("rune-markdown--basic", markdownBasic),
    ("rune-markdown--link-hover", markdownLinkHover),
    ("rune-markdown--link-popover", markdownLinkPopover),
    ("rune-markdown--streaming", markdownStreaming),
    ("rune-markdown--stream-tail", markdownStreamTail),
    ("rune-markdown--walkthrough", markdownWalkthrough),
    ("rune-markdown--diagrams", markdownDiagrams),
    ("rune-markdown--lenient", markdownLenient),
    ("rune-markdown--mermaid-shapes", markdownMermaidShapes),
    ("rune-markdown--mermaid-charts", markdownMermaidCharts),
    ("rune-markdown--mermaid-maps", markdownMermaidMaps),
    ("rune-markdown--mermaid-git", markdownMermaidGit),
    ("rune-markdown--mermaid-data", markdownMermaidData),
    ("rune-markdown--mermaid-systems", markdownMermaidSystems),
    ("rune-markdown--mermaid-flows", markdownMermaidFlows),
    ("rune-markdown--mermaid-hover", markdownMermaidHover),
    ("rune-markdown--mermaid-streaming", markdownMermaidStreaming),
    ("rune-markdown--mermaid-plan", markdownMermaidPlan),
    ("rune-markdown--mermaid-plan-zoomed", markdownMermaidPlanZoomed),
    ("rune-markdown--mermaid-large", markdownMermaidLarge),
    ("rune-markdown--table-styles", markdownTableStyles),
    ("rune-markdown--code", markdownCode),
    ("rune-markdown--styled", markdownStyled),
    ("rune-markdown--wrap-and-frames", markdownWrapAndFrames),
    ("rune-markdown--hard-breaks", markdownHardBreaks),
    ("rune-markdown--shortcuts", markdownShortcuts),
    ("rune-text--selectable-help", textSelectableHelp),
    ("rune-text--truncate-middle", textTruncateMiddle),
    ("rune-text--max-lines-elide", textMaxLinesElide),
    ("rune-text--nowrap-input", textNowrapInput),
    ("rune-text--align-y-input", textAlignYInput),
    ("rune-dialog--fit", dialogFit),
    ("rune-dialog--close-disabled", dialogCloseDisabled),
    ("rune-popup-list--composer", popupListComposer),
    ("rune-popup-list--rich-inline", popupListRichInline),
    ("rune-scroll-bar--basic", scrollBarBasic),
    ("rune-scroll-bar--grow", scrollBarGrow),
    ("rune-scroll-bar--styled", scrollBarStyled),
    ("rune-scroll-bar--xy", scrollBarXY),
    ("rune-sidebar--reorder", sidebarReorder),
    ("components-file-icon--samples", fileIconSamples),
    ("components-file-icon--folder", fileIconFolder),
    ("ui-icon--gallery", iconGallery),
    ("rune-icon--catalog", iconCatalog),
    ("rune-file-icon--catalog", fileIconCatalog),
    ("rune-tree-icon--catalog", treeIconCatalog),
    ("rune-tree--files", fileTreeStory),
    ("rune-tree--scroll-menu", fileTreeScrollMenu),
    ("rune-tree--lazy-branches", fileTreeLazyBranches),
    ("rune-tree--checkboxes", fileTreeCheckboxes),
    ("rune-split-view--flat-main", splitViewFlatMain),
    ("rune-table--options", tableOptions),
    ("rune-table--wide", tableWide),
    ("rune-table--overscan", tableOverscan),
    ("rune-table--virtual-columns", tableVirtualColumns),
    ("rune-diff--localized", diffLocalized),
    ("rune-diff--custom", diffCustom),
    ("rune-diff--scroll-bars", diffScrollBars),
    ("rune-image--decode", imagesDecode),
]

/// Stories whose web version opens an overlay (matches upstream `OPENED`).
public let galleryOpenedOverlays: [(storyId: String, overlayKey: String)] = [
    ("ui-dialog--basic", "dialog"),
    ("rune-dialog--fit", "dialog-fit"),
    ("rune-dialog--close-disabled", "dialog-close-disabled"),
    ("rune-popup-list--composer", "popup-list"),
    ("ui-menu--basic", "menu-basic"),
    ("ui-menu--rich", "menu-rich"),
    ("ui-menu--with-checkbox", "menu-checkbox"),
    ("ui-menu--with-radio", "menu-radio"),
    ("ui-menu--with-submenu", "menu-submenu"),
    ("rune-menu--submenu-options", "menu-submenu-options"),
    ("ui-menu--appearances", "menu-appearances"),
    ("ui-select--playground", "select-playground"),
    ("ui-select--grouped", "select-grouped"),
    ("rune-select--states", "select-states"),
    ("components-popover--basic", "popover-basic"),
    ("components-popover--controlled", "popover-controlled"),
    ("rune-popover--bounded", "popover-bounded"),
    ("rune-popover--wheel-outside", "popover-wheel-outside"),
    ("components-hover-card--basic", "card"),
    ("rune-hover-card--placements", "hc-right-end"),
    ("rune-overlays--tx-callbacks", "tx-popover"),
    ("ui-tooltip--simple", "tip-simple"),
    ("ui-tooltip--with-keybind", "tip-keybind"),
    ("ui-tooltip--path", "tip-path"),
    ("ui-tooltip--title-description", "tip-title-description"),
    ("rune-tooltip--help-arrow", "help-arrow"),
    ("ui-toast--all-examples", "toast"),
]

public func initialOpenOverlay(for storyId: String) -> String? {
    galleryOpenedOverlays.first(where: { $0.storyId == storyId })?.overlayKey
}

public func applyStorySetup(_ state: inout GalleryState, storyId: String) {
    state.story = storyId
    state.knobs.set(galleryShortcutSpans, 0)
    state.knobs.close()
    state.combo = ComboboxState()
    state.comboAnimated = ComboboxState()
    state.comboLocalized = ComboboxState()
    state.reorder = GalleryReorderDemo()
    if storyId == "rune-combobox--searchable" {
        _ = state.combo.step(.toggle(current: nil))
    }
    if storyId == "rune-combobox--animated-filter" {
        _ = state.comboAnimated.step(.toggle(current: nil))
    }
    if storyId == "rune-combobox--localized" {
        _ = state.comboLocalized.step(.toggle(current: nil))
    }
    if storyId == "rune-popup-list--composer" {
        state.edits[7] = TextEdit("/")
        state.edits[7].focused = true
    }
    if storyId == "rune-text--nowrap-input" {
        state.nowrapCode = TextEdit(galleryNowrapCode)
        state.nowrapCode.focused = true
    }
    if storyId == "rune-text--align-y-input" {
        state.alignYEdits = [
            TextEdit("Vertically centred single-line text"),
            TextEdit(""),
            TextEdit("Bottom-aligned (Align::End)"),
            TextEdit("Default top-aligned (Align::Start)"),
        ]
        state.alignYEdits[0].setCursor(utf8Offset: 10)
        state.alignYEdits[0].focused = true
    }
    if storyId == "rune-textarea--composer" {
        state.edits[8] = TextEdit("Draft a release note in a borderless composer container.")
        state.edits[9] = TextEdit("feat(rune-kit): add plain, trailing, and scroll_bar builders to TextArea so long messages wrap clear of the trailing Commit button and scroll cleanly.")
        state.edits[10] = TextEdit("Line 1: Borderless plain() mode\nLine 2: Bottom-end trailing(El) slot\nLine 3: Built-in scroll_bar(true)\nLine 4: Custom scroll_bar_styled(style)\nLine 5: Works with auto_grow and max_height\nLine 6: Keeps focus while dragging the thumb\nLine 7: RTL inline-end placement\nLine 8: Accessible editor and trailing action")
    }
    if storyId == "rune-text-input--read-only" {
        state.readOnlyEdits = [
            TextEdit("https://api.example.com/v1/workspaces/rune"),
            TextEdit("fn preview(input: &str) -> usize {\n    // Move with arrows, Shift+arrows, Home/End, or word steps.\n    input.lines().count()\n}"),
        ]
        state.readOnlyEdits[1].setCursor(utf8Offset: 3)
        state.readOnlyEdits[1].focused = true
        state.pick.removeValue(forKey: "ro-status")
    }
    if storyId == "rune-textarea--code-keys" {
        state.edits[11] = TextEdit("fn greet(name: &str) {\n    println!(\"hello, {name}\");\n}")
        state.edits[11].setCursor(utf8Offset: 3)
        state.edits[11].focused = true
    }
    if storyId == "rune-textarea--focus-caret" {
        state.focusCaretEdit = TextEdit(galleryFocusCaretSample())
    }
    if storyId == "rune-split-view--flat-main" {
        state.splitSidebar.setOpen(true)
        state.splitInspector.setOpen(true)
    }
    if storyId == "rune-table--options" {
        state.table = TableState().key("log-table").multiSelect(true)
        state.table.select("log-15")
        state.tableRows = 16
        state.tableMenu = nil
    }
    if storyId == "rune-table--wide" {
        state.table = TableState().key("wide-table")
        state.table.hideColumn("region")
        state.tableMenu = nil
    }
    if storyId == "rune-table--overscan" {
        state.table = TableState().key("overscan-table")
        state.pick["table-overscan"] = "tight"
        state.tableMenu = nil
    }
    if storyId == "rune-table--virtual-columns" {
        state.table = TableState().key("vc-table")
        state.pick["table-frozen"] = "2"
        state.pick.removeValue(forKey: "vc-last")
        state.tableMenu = nil
    }
    if storyId == "rune-image--decode" {
        state.images.enter(wait: true)
    }
    if storyId == "rune-tree--lazy-branches" {
        state.lazyFiles = galleryLazyFiles()
        state.lazyLoaded.removeAll()
    }
    if storyId == "rune-tree--checkboxes" {
        state.checkboxFiles = galleryCheckboxFiles()
        state.checkboxChecked = galleryCheckboxChecked()
    }
    if storyId == "rune-focus--key-preview" {
        state.keyPreviewEdit = TextEdit("")
        state.keyPreviewEdit.focused = true
        state.on.insert("kp-tip")
        state.on.insert("kp-list")
        state.pick.removeValue(forKey: "kp-log")
    }
    if storyId == "rune-menu--field-menu-fallback" {
        state.fieldMenuEdit = TextEdit("Select text, right-click or press Shift+F10")
        state.fieldMenuEdit.setSelection(anchor: 0, focus: 11)
        state.on.insert("fm-preview")
    }
    state.fieldMenu = nil
    state.treeMenu = nil
    state.treeAction = nil
    state.menuAt = nil
    state.linkPopover = nil
    state.linkHover = nil
    state.open = initialOpenOverlay(for: storyId)
}

/// Virtualized scrollable index of every story, building only rows in and near the viewport
/// (`examples/kit-gallery/src/stories/index.rs`).
public func galleryIndexView(_ s: GalleryState, _ k: Kit, overlays: inout [El<GalleryState>]) -> El<GalleryState> {
    collectOpenOverlays(s, k, layer: &overlays)
    let rows: El<GalleryState> = col()
        .key("index")
        .wFull()
        .p(24)
        .gap(24)
        .growth(GrowthSpec())
        .virtualRows(
            count: galleryStories.count,
            estimatedRowHeight: 120,
            key: { _, i in galleryStories[i].id },
            build: { st, i in
                let (id, renderFn) = galleryStories[i]
                var discard: [El<GalleryState>] = []
                return col().wFull().gap(8)
                    .child(galleryCaption(k, id))
                    .child(renderFn(st, k, &discard))
            }
        )
    return col()
        .key("index-scroll")
        .wFull()
        .grow(1)
        .minH(0)
        .scroll(stickBottom: false)
        .child(rows)
}

private func collectOpenOverlays(_ s: GalleryState, _ k: Kit, layer: inout [El<GalleryState>]) {
    if s.combo.isOpen { _ = comboboxSearchable(s, k, &layer) }
    if s.comboAnimated.isOpen { _ = comboboxAnimatedFilter(s, k, &layer) }
    if s.comboLocalized.isOpen { _ = comboboxLocalized(s, k, &layer) }
    if s.is("kp-tip") { _ = comboboxKeyPreview(s, k, &layer) }
    if s.is("fm-preview") && s.fieldMenu == nil { _ = menuFieldMenuFallback(s, k, &layer) }
    if s.menuAt != nil { _ = textInputHooks(s, k, &layer) }
    if s.linkHover != nil { _ = markdownLinkHover(s, k, &layer) }
    if s.linkPopover != nil { _ = markdownLinkPopover(s, k, &layer) }
    if let tm = s.treeMenu {
        switch tm.which {
        case "files": _ = fileTreeStory(s, k, &layer)
        case "scroll": _ = fileTreeScrollMenu(s, k, &layer)
        default: break
        }
    }
    if let tbm = s.tableMenu {
        switch tbm.which {
        case "options": _ = tableOptions(s, k, &layer)
        case "wide": _ = tableWide(s, k, &layer)
        default: break
        }
    }
    if let open = s.open {
        let story: GalleryStoryRenderer?
        switch open {
        case "popup-list": story = popupListComposer
        case "dialog": story = dialogBasic
        case "dialog-fit": story = dialogFit
        case "dialog-close-disabled": story = dialogCloseDisabled
        case "motion-dialog": story = motionFocusModal
        case "select-playground": story = selectPlayground
        case "select-grouped": story = selectGrouped
        case "select-invalid": story = selectInvalid
        case "select-states": story = selectStates
        case "select-with-field": story = selectWithField
        case "step-closed": story = selectStepClosed
        case "popover-basic": story = popoverBasic
        case "popover-controlled": story = popoverControlled
        case "popover-bounded": story = popoverBounded
        case "popover-wheel-outside": story = popoverWheelOutside
        case "menu-basic": story = menuBasic
        case "menu-appearances": story = menuAppearances
        case "menu-rich": story = menuRich
        case "menu-checkbox": story = menuCheckbox
        case "menu-radio": story = menuRadio
        case "menu-submenu": story = menuSubmenu
        case "menu-submenu-options": story = menuSubmenuOptions
        case "tip-simple": story = tooltipSimple
        case "tip-keybind": story = tooltipKeybind
        case "tip-path": story = tooltipPath
        case "tip-title-description": story = tooltipTitleDescription
        case "card": story = hoverCardBasic
        case "hc-left-start", "hc-left-end", "hc-right-end": story = hoverCardPlacements
        case "om-menu", "om-select", "om-popover", "om-dialog": story = overlaysMetrics
        case "tx-popover", "tx-select": story = overlaysTxCallbacks
        case "toast": story = toastAll
        default: story = nil
        }
        if let f = story {
            _ = f(s, k, &layer)
        }
    }
}

public func renderGalleryStory(_ s: GalleryState, _ k: Kit, overlays: inout [El<GalleryState>]) -> El<GalleryState> {
    if let dynamic = RuneKitGalleryScene.storyRegistry.collect().last(where: { $0.id == s.story }) {
        return dynamic.render(s, k, &overlays)
    }
    if let match = galleryStories.first(where: { $0.id == s.story }) {
        return match.render(s, k, &overlays)
    }
    return galleryIndexView(s, k, overlays: &overlays)
}

public func galleryView(_ s: GalleryState, _ cx: inout Cx<GalleryState>) -> El<GalleryState> {
    if s.reduced {
        cx.reducedMotion(true)
    } else if s.explorer {
        cx.reducedMotion(false)
    }
    let dark = s.appearance.resolve(cx.systemDark)
    let base = resolveGalleryKit(s, dark: dark, hotTheme: cx.theme())
    let k = cx.systemIncreasedContrast() ? base.increasedContrast() : base
    if s.story == "rune-tooltip--help-arrow" {
        cx.helpLook(
            TooltipStyle.fromKit(k, .compact)
                .helpLook()
                .side(.top)
                .arrow(5)
        )
    }
    var overlays: [El<GalleryState>] = []
    func withOverlays(_ frame: El<GalleryState>) -> El<GalleryState> {
        mountLiveFieldMenu(s, k, layer: &overlays)
        mountLivePopupMenu(s, k, &overlays)
        if s.knobs.open {
            overlays.append(RuneKnobs.layer(knobs: s.knobs, groups: galleryKnobGroups,
                                            style: dark ? .dark() : .light(), keyPath: \.knobs))
        }
        return root(frame, overlays)
    }
    if s.explorer {
        let frame = GalleryExplorer.view(s, &cx, k, dark: dark, overlays: &overlays)
        return withOverlays(frame)
    }
    let insets = cx.safeArea()
    let top = insets.count > 0 ? insets[0] : 0
    let right = insets.count > 1 ? insets[1] : 0
    let bottomInset = insets.count > 2 ? insets[2] : 0
    let left = insets.count > 3 ? insets[3] : 0
    let bottom = max(bottomInset, cx.keyboardInset())
    let body = renderGalleryStory(s, k, overlays: &overlays)
    let frame: El<GalleryState>
    if s.story == "index" {
        frame = col()
            .key("frame")
            .sizeFull()
            .pt(top)
            .pr(right)
            .pb(bottom)
            .pl(left)
            .bg(k.c.page)
            .child(body)
    } else {
        // Storybook's decorator: the page colour and 24 px of padding around the story.
        frame = col()
            .key("frame")
            .bg(k.c.page)
            .pt(24 + top)
            .pr(24 + right)
            .pb(24 + bottom)
            .pl(24 + left)
            .child(body)
    }
    return withOverlays(frame)
}

public func galleryHandleKey(_ s: inout GalleryState, _ ev: KeyEvent, _ tx: inout Tx) -> Bool {
    if RuneKnobs.key(&s.knobs, event: ev) { return true }
    if ev.key == .escape, s.open != nil {
        s.open = nil
        return true
    }
    return false
}

/// Dynamic story entry registered into `RuneKitGalleryScene.storyRegistry` for hot-reloaded story modules.
public struct GalleryDynamicStory: Sendable {
    public let id: String
    public let render: @Sendable (GalleryState, Kit, inout [El<GalleryState>]) -> El<GalleryState>

    public init(
        id: String,
        render: @escaping @Sendable (GalleryState, Kit, inout [El<GalleryState>]) -> El<GalleryState>
    ) {
        self.id = id
        self.render = render
    }
}

private final class GalleryThemeRetainer: @unchecked Sendable {
    private static let shared = GalleryThemeRetainer()
    private let lock = NSLock()
    private var retained: [HotThemeLoader] = []
    static func retain(_ loader: HotThemeLoader) {
        shared.lock.lock()
        shared.retained.append(loader)
        shared.lock.unlock()
    }
}

public enum RuneKitGalleryScene {
    /// Hot-reloadable distributed registry allowing dylib story modules to `replace(module:)` stories live.
    public static let storyRegistry = DistributedRegistry<GalleryDynamicStory>()

    public static func buildSpec() -> AppSpec<GalleryState> {
        let wakerBox = GalleryWakerBox()
        var spec = AppSpec<GalleryState>(
            title: "Rune Components",
            size: Vec2(1120, 720),
            dark: true,
            state: GalleryState.initFromArgs(),
            onKey: galleryHandleKey,
            view: galleryView
        )
        .setup { waker in
            wakerBox.store(waker)
        }
        .poll { st, _, _ in
            if let w = wakerBox.takeOnce() {
                st.images.setWaker(w)
            }
            if (st.story == "index" || st.story == "rune-image--decode") && !st.images.isLoaded {
                st.images.enter(wait: false)
            }
            return false
        }
        spec = spec.scene("index") { st in
            st.story = "index"
            st.open = nil
            st.combo = ComboboxState()
            st.comboAnimated = ComboboxState()
            st.comboLocalized = ComboboxState()
        }
        for story in galleryStories {
            let storyId = story.id
            spec = spec.scene(storyId) { st in
                applyStorySetup(&st, storyId: storyId)
            }
        }
        return spec
    }

    public static func buildApp() -> App<GalleryState> {
        let wakerBox = GalleryWakerBox()
        var app = App(
            "Rune Components",
            size: Vec2(1120, 720),
            init: { GalleryState.initFromArgs() },
            view: galleryView
        )
        .fonts(OpenCodeTheme.fonts)
        .families([OpenCodeTheme.families.sans, OpenCodeTheme.families.mono])
        .setup { waker in
            wakerBox.store(waker)
        }
        .poll { st, _, _ in
            if let w = wakerBox.takeOnce() {
                st.images.setWaker(w)
            }
            if (st.story == "index" || st.story == "rune-image--decode") && !st.images.isLoaded {
                st.images.enter(wait: false)
            }
            return false
        }
        .onKey(galleryHandleKey)
        .onFieldMenu { st, req, _ in
            st.fieldMenu = req
            st.on.remove("fm-preview")
        }
        .onPopupMenu { st, req, _ in
            st.popupMenu = req
        }
        .scene("index") { st, _ in
            st.story = "index"
            st.open = nil
            st.combo = ComboboxState()
            st.comboAnimated = ComboboxState()
            st.comboLocalized = ComboboxState()
        }
        for story in galleryStories {
            let storyId = story.id
            app = app.scene(storyId) { st, _ in
                applyStorySetup(&st, storyId: storyId)
            }
        }
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--hot-theme"), idx + 1 < args.count {
            let url = URL(fileURLWithPath: args[idx + 1])
            let handle = app.handle()
            if let loader = try? HotThemeLoader(url: url, dark: true, handle: handle) {
                GalleryThemeRetainer.retain(loader)
            }
        }
        return app
    }

    public static func defaultLookGolden() -> String? {
        #if os(macOS)
        let resources = Bundle.installedModule("RuneKitGalleryScene", fallback: .module)
        #else
        let resources = Bundle.module
        #endif
        guard let url = resources.url(forResource: "default-look", withExtension: "txt", subdirectory: "golden")
            ?? resources.url(forResource: "default-look", withExtension: "txt") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
