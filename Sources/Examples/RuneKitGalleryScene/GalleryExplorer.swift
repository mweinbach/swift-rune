import Foundation
import OpenCodeTheme
import Rune
import RuneKit

/// Interactive desktop explorer shell for `kit-gallery` (`examples/kit-gallery/src/explorer.rs`,
/// upstream c2bc335bb).
///
/// Active on native when launched with `--explorer` (upstream also enables it by default on
/// `wasm32`). Plain native runs and `--scene` / `--snap` renders bypass this shell so headless
/// golden diffs stay untouched. On web, the initial URL supplies optional theme, kit and
/// story choices, and subsequent navigation replaces only the fragment.
public enum GalleryExplorer {
    /// Appearance override for the interactive explorer toolbar (`explorer::Appearance`).
    public enum Appearance: Sendable, Equatable, Hashable {
        case system
        case light
        case dark

        public func resolve(_ systemDark: Bool) -> Bool {
            switch self {
            case .system: return systemDark
            case .light: return false
            case .dark: return true
            }
        }

        public var index: Int {
            switch self {
            case .system: return 0
            case .light: return 1
            case .dark: return 2
            }
        }

        public static func fromIndex(_ index: Int) -> Appearance {
            switch index {
            case 1: return .light
            case 2: return .dark
            default: return .system
            }
        }
    }

    /// Active theme kit selection shown in the explorer toolbar (`explorer::ThemeChoice`).
    public enum ThemeChoice: Sendable, Equatable, Hashable {
        case openCode
        case neutral
        case palette

        public static func fromState(_ s: GalleryState) -> ThemeChoice {
            if s.palette { return .palette }
            if s.neutral { return .neutral }
            return .openCode
        }

        public var index: Int {
            switch self {
            case .openCode: return 0
            case .neutral: return 1
            case .palette: return 2
            }
        }

        public func apply(_ s: inout GalleryState) {
            s.neutral = self == .neutral
            s.palette = self == .palette
        }

        public static func fromIndex(_ index: Int) -> ThemeChoice {
            switch index {
            case 1: return .neutral
            case 2: return .palette
            default: return .openCode
            }
        }
    }

    /// Filters all gallery story ids by whitespace-separated case-insensitive tokens
    /// (`explorer::filtered_stories`).
    public static func filteredStories(_ query: String) -> [String] {
        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() }
        let ids = galleryStories.map(\.id)
        if tokens.isEmpty {
            return ids
        }
        return ids.filter { id in
            let lower = id.lowercased()
            let pretty = formatStoryLabel(id).lowercased()
            return tokens.allSatisfy { lower.contains($0) || pretty.contains($0) }
        }
    }

    /// Apply the browser's initial choices without rewriting its history.
    static func applyBrowserURL(_ url: String, to state: inout GalleryState) {
        guard let location = URLComponents(string: url) else { return }
        let items = location.queryItems ?? []
        func query(_ name: String) -> String? {
            items.first { $0.name == name }?.value?.lowercased()
        }
        switch query("theme") {
        case "system": state.appearance = .system
        case "light": state.appearance = .light
        case "dark": state.appearance = .dark
        default: break
        }
        switch query("kit") {
        case "opencode": ThemeChoice.openCode.apply(&state)
        case "neutral": ThemeChoice.neutral.apply(&state)
        case "palette": ThemeChoice.palette.apply(&state)
        default: break
        }
        guard let id = location.fragment?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        if id == "index" || id == "all" {
            state.story = "index"
        } else if galleryStories.contains(where: { $0.id == id }) {
            applyStorySetup(&state, storyId: id)
        }
    }

    static func browserURL(_ url: String, selecting id: String) -> String? {
        guard var location = URLComponents(string: url) else { return nil }
        location.fragment = id == "index" ? nil : id
        return location.string
    }

    private static func syncFragment(_ id: String) {
        #if os(WASI)
        guard let current = WebApp.currentURL(), let next = browserURL(current, selecting: id) else { return }
        try? WebApp.replaceURL(next)
        #endif
    }

    /// Switches the active story, running its scene initializer when isolating one story
    /// (`explorer::select_story`).
    public static func selectStory(_ s: inout GalleryState, _ id: String) {
        if id == "index" {
            s.story = "index"
            s.open = nil
            s.menuAt = nil
            s.linkPopover = nil
            s.linkHover = nil
            s.fieldMenu = nil
            s.popupMenu = nil
            s.treeMenu = nil
            s.tableMenu = nil
        } else if galleryStories.contains(where: { $0.id == id }) {
            applyStorySetup(&s, storyId: id)
        } else {
            return
        }
        syncFragment(id)
    }

    /// Steps to the previous or next story in `galleryStories` (`explorer::step_story`).
    public static func stepStory(_ s: inout GalleryState, _ delta: Int) {
        let total = galleryStories.count
        if total == 0 { return }
        let nextIdx: Int
        if let idx = galleryStories.firstIndex(where: { $0.id == s.story }) {
            nextIdx = ((idx + delta) % total + total) % total
        } else {
            nextIdx = delta >= 0 ? 0 : total - 1
        }
        selectStory(&s, galleryStories[nextIdx].id)
    }

    /// Formats a story id such as `ui-button--variants` into `button · variants`.
    public static func formatStoryLabel(_ id: String) -> String {
        var stripped = Substring(id)
        for prefix in ["ui-", "rune-", "components-"] where stripped.hasPrefix(prefix) {
            stripped = stripped.dropFirst(prefix.count)
            break
        }
        if let range = stripped.range(of: "--") {
            let group = stripped[..<range.lowerBound].replacingOccurrences(of: "-", with: " ")
            let variant = stripped[range.upperBound...].replacingOccurrences(of: "-", with: " ")
            return "\(group) · \(variant)"
        }
        return stripped.replacingOccurrences(of: "-", with: " ")
    }

    private static func hRule(_ key: String, _ k: Kit) -> El<GalleryState> {
        el().key(key).wFull().h(1).bg(k.c.borderWeak).a11yHidden()
    }

    private static func vRule(_ key: String, _ k: Kit) -> El<GalleryState> {
        el().key(key).w(1).hFull().bg(k.c.borderWeak).a11yHidden()
    }

    /// Renders the interactive explorer shell around the gallery body (`explorer::view`).
    public static func view(
        _ s: GalleryState,
        _ cx: inout Cx<GalleryState>,
        _ k: Kit,
        dark: Bool,
        overlays: inout [El<GalleryState>]
    ) -> El<GalleryState> {
        _ = dark // Browser `color-scheme` sync is wasm-only.
        #if os(WASI)
        WebApp.setDocumentColorScheme(dark: dark)
        #endif
        let insets = cx.safeArea()
        let top = insets.count > 0 ? insets[0] : 0
        let right = insets.count > 1 ? insets[1] : 0
        let bottomInset = insets.count > 2 ? insets[2] : 0
        let left = insets.count > 3 ? insets[3] : 0
        let bottom = max(bottomInset, cx.keyboardInset())
        let width = cx.layoutSize("explorer-root").map { $0[0] } ?? 1120
        let compact = width < 820

        let body = renderGalleryStory(s, k, overlays: &overlays)
        let bar = topbar(s, k, compact: compact)
        let stage = stageView(s, k, body)

        var content: El<GalleryState> = row().key("explorer-body").wFull().grow(1).minH(0)
        if s.sidebarOpen {
            content = content.child(sidebar(s, k, compact: compact)).child(vRule("explorer-sidebar-rule", k))
        }
        content = content.child(stage)

        return col()
            .key("explorer-root")
            .wFull()
            .hFull()
            .pt(top)
            .pr(right)
            .pb(bottom)
            .pl(left)
            .bg(k.c.page)
            .child(bar)
            .child(hRule("explorer-topbar-rule", k))
            .child(content)
    }

    private static func topbar(_ s: GalleryState, _ k: Kit, compact: Bool) -> El<GalleryState> {
        let toggle = IconButton<GalleryState>(
            key: "explorer-sidebar-toggle",
            svg: s.sidebarOpen ? OpenCodeIcons.sidebarActive : OpenCodeIcons.sidebar
        )
        .label(s.sidebarOpen ? "Hide sidebar" : "Show sidebar")
        .variant(.ghost)
        .controlSize(.small)
        .onPress { $0.sidebarOpen.toggle() }
        .build(k)

        let brand: El<GalleryState> = row()
            .key("explorer-brand")
            .gap(8)
            .centerY()
            .child(
                text("Rune Components")
                    .font(TextStyle(size: 14, weight: 600, lineHeight: 20))
                    .color(k.c.textBase)
            )
            .child(
                Badge("\(galleryStories.count)")
                    .variant(.subtle)
                    .build(k)
                    .key("explorer-total-badge")
            )

        let appearance = SegmentedControl<GalleryState>(labels: ["System", "Light", "Dark"], selected: s.appearance.index)
            .label("Appearance")
            .onPick { st, i, _ in st.appearance = Appearance.fromIndex(i) }
            .build(k)
            .key("explorer-appearance")

        let kitPicker = SegmentedControl<GalleryState>(
            labels: ["OpenCode", "Neutral", "Palette"],
            selected: ThemeChoice.fromState(s).index
        )
        .label("Theme kit")
        .onPick { st, i, _ in ThemeChoice.fromIndex(i).apply(&st) }
        .build(k)
        .key("explorer-kit")

        let reduced = Button<GalleryState>(key: "explorer-reduced", s.reduced ? "Reduced" : "Motion")
            .variant(s.reduced ? .contrast : .ghost)
            .controlSize(.small)
            .onPress { $0.reduced.toggle() }
            .build(k)

        let home: El<GalleryState> = row()
            .key("explorer-home")
            .href("/rune/")
            .h(28)
            .px(10)
            .rounded(k.radius.sm)
            .centerY()
            .hover(k.c.hover)
            .child(text("Rune ↗").font(k.ty.uiCompact).color(k.c.textMuted))

        var controls: El<GalleryState> = row()
            .key("explorer-controls")
            .gap(8)
            .centerY()
            .flexWrap()
            .child(appearance)
            .child(kitPicker)
        if !compact {
            controls = controls.child(reduced).child(home)
        }

        return row()
            .key("explorer-topbar")
            .role(.banner)
            .wFull()
            .minH(52)
            .px(12)
            .py(8)
            .gap(12)
            .centerY()
            .justifyBetween()
            .flexWrap()
            .bg(k.c.layer01)
            .child(row().key("explorer-left").gap(8).centerY().child(toggle).child(brand))
            .child(controls)
    }

    private static func sidebar(_ s: GalleryState, _ k: Kit, compact: Bool) -> El<GalleryState> {
        let matches = filteredStories(s.search.text)
        let matchCount = matches.count
        let total = galleryStories.count
        let hasQuery = !s.search.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var searchBar: El<GalleryState> = row()
            .key("explorer-search-row")
            .wFull()
            .gap(6)
            .centerY()
            .child(
                col().key("explorer-search-box").w(0).grow(1).minW(0).child(
                    TextInput<GalleryState>(key: "explorer-search", \.search)
                        .placeholder("Filter stories…")
                        .build(k)
                        .wFull()
                )
            )
        if hasQuery {
            searchBar = searchBar.child(
                IconButton<GalleryState>(key: "explorer-search-clear", svg: OpenCodeIcons.closeSmall)
                    .label("Clear filter")
                    .variant(.ghost)
                    .controlSize(.small)
                    .onPress { $0.search = TextEdit("") }
                    .build(k)
            )
        }

        let allActive = s.story == "index"
        let allRow: El<GalleryState> = row()
            .key("explorer-story-all")
            .role(.button)
            .label("All stories")
            .focusable(true)
            .wFull()
            .h(32)
            .px(10)
            .rounded(k.radius.sm)
            .centerY()
            .justifyBetween()
            .bg(allActive ? k.c.layer02 : Color.transparent)
            .hover(k.c.hover)
            .onClick { selectStory(&$0, "index") }
            .child(
                text("All stories")
                    .font(TextStyle(size: 13, weight: allActive ? 600 : 500, lineHeight: 18))
                    .color(allActive ? k.c.textBase : k.c.textMuted)
            )
            .child(text("\(total)").font(k.ty.small).color(k.c.textFaint))

        let listBody: El<GalleryState>
        if matches.isEmpty {
            listBody = col()
                .key("explorer-empty")
                .wFull()
                .p(16)
                .gap(4)
                .child(text("No matching stories").font(k.ty.uiCompact).color(k.c.textMuted))
                .child(
                    text("Try button, dialog, markdown, table, or diff.")
                        .font(k.ty.small)
                        .color(k.c.textFaint)
                        .wrap(.wrap)
                )
        } else {
            listBody = col()
                .key("explorer-story-rows")
                .wFull()
                .gap(2)
                .growth(GrowthSpec())
                .virtualRows(
                    count: matchCount,
                    estimatedRowHeight: 32,
                    key: { _, i in "explorer-story-\(matches[i])" },
                    build: { st, i in
                        let id = matches[i]
                        let active = st.story == id
                        return row()
                            .key("explorer-story-\(id)")
                            .role(.button)
                            .label(id)
                            .focusable(true)
                            .wFull()
                            .h(30)
                            .px(10)
                            .rounded(k.radius.sm)
                            .centerY()
                            .bg(active ? k.c.layer02 : Color.transparent)
                            .hover(k.c.hover)
                            .onClick { selectStory(&$0, id) }
                            .child(
                                text(formatStoryLabel(id))
                                    .font(TextStyle(size: 12.5, weight: active ? 600 : 400, lineHeight: 18))
                                    .color(active ? k.c.textBase : k.c.textMuted)
                                    .singleLine()
                            )
                    }
                )
        }

        var header: El<GalleryState> = col()
            .key("explorer-sidebar-head")
            .wFull()
            .p(10)
            .gap(8)
            .child(searchBar)
            .child(allRow)
        if hasQuery {
            header = header.child(
                text("\(matchCount) of \(total) stories")
                    .key("explorer-match-count")
                    .font(k.ty.small)
                    .color(k.c.textFaint)
                    .px(4)
            )
        }

        let listScroll = col()
            .key("explorer-list-scroll")
            .wFull()
            .grow(1)
            .minH(0)
            .p(8)
            .scroll(stickBottom: false)
            .child(listBody)
            .scrollBar(k, viewportKey: "explorer-list-scroll")

        return col()
            .key("explorer-sidebar")
            .role(.navigation)
            .label("Component stories")
            .w(compact ? 220 : 268)
            .hFull()
            .bg(k.c.layer01)
            .child(header)
            .child(hRule("explorer-sidebar-head-rule", k))
            .child(listScroll)
    }

    private static func stageView(_ s: GalleryState, _ k: Kit, _ body: El<GalleryState>) -> El<GalleryState> {
        if s.story == "index" {
            return col()
                .key("explorer-stage")
                .role(.main)
                .label("Component gallery")
                .w(0)
                .grow(1)
                .minW(0)
                .hFull()
                .bg(k.c.page)
                .child(body)
        }

        let prev = IconButton<GalleryState>(key: "explorer-prev", svg: OpenCodeIcons.chevronLeft)
            .label("Previous story")
            .variant(.ghost)
            .controlSize(.small)
            .onPress { stepStory(&$0, -1) }
            .build(k)

        let next = IconButton<GalleryState>(key: "explorer-next", svg: OpenCodeIcons.chevronRight)
            .label("Next story")
            .variant(.ghost)
            .controlSize(.small)
            .onPress { stepStory(&$0, 1) }
            .build(k)

        let allButton = Button<GalleryState>(key: "explorer-back-all", "All stories")
            .variant(.ghost)
            .controlSize(.small)
            .onPress { selectStory(&$0, "index") }
            .build(k)

        let storyHeader: El<GalleryState> = row()
            .key("explorer-story-header")
            .wFull()
            .px(24)
            .py(10)
            .gap(12)
            .centerY()
            .justifyBetween()
            .child(
                row()
                    .key("explorer-story-meta")
                    .gap(10)
                    .centerY()
                    .child(
                        text(formatStoryLabel(s.story))
                            .font(TextStyle(size: 14, weight: 600, lineHeight: 20))
                            .color(k.c.textBase)
                    )
                    .child(
                        text(s.story)
                            .font(TextStyle(size: 12, weight: 400, lineHeight: 16).mono())
                            .color(k.c.textFaint)
                    )
            )
            .child(
                row()
                    .key("explorer-story-nav")
                    .gap(4)
                    .centerY()
                    .child(prev)
                    .child(next)
                    .child(allButton)
            )

        let canvasScroll = col()
            .key("explorer-stage-scroll")
            .wFull()
            .grow(1)
            .minH(0)
            .p(28)
            .scroll(stickBottom: false)
            .child(body)
            .scrollBar(k, viewportKey: "explorer-stage-scroll")

        return col()
            .key("explorer-stage")
            .role(.main)
            .label(s.story)
            .w(0)
            .grow(1)
            .minW(0)
            .hFull()
            .bg(k.c.page)
            .child(storyHeader)
            .child(hRule("explorer-story-header-rule", k))
            .child(canvasScroll)
    }
}
