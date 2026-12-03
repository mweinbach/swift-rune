import Foundation
import Testing
@testable import Rune
@testable import RuneKit
@testable import RuneKitGallery

/// Headless regression tests for the interactive `kit-gallery` explorer mode
/// (`examples/kit-gallery/src/explorer_tests.rs`, upstream c2bc335bb) plus the new
/// `rune-number-field--scrub` (fdb9e7c4f) and `rune-tree--checkboxes` (db1c0bc2b) stories.
@Suite("Sync3355 Kit Gallery explorer + new stories", .serialized)
@MainActor
struct Sync3355KitGalleryExplorerTests {
    private func duplicatePaths(_ rt: Runtime<GalleryState>) -> [String] {
        rt.elements()
            .filter { ($0.key?.contains("#dup") ?? false) || $0.path.contains("#dup") }
            .map(\.path)
    }

    private func explorerRuntime() -> Runtime<GalleryState> {
        let rt = RuneKitGalleryScene.buildApp().headlessRuntime(size: Vec2(1120, 720), env: Env(systemDark: true, scale: 1.0))
        rt.update { s, _ in s.explorer = true }
        rt.frame(at: 0)
        return rt
    }

    private func center(_ rt: Runtime<GalleryState>, _ key: String) throws -> Vec2 {
        let r = try #require(rt.element(byKey: key)?.rect, "\(key) mounts")
        return Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
    }

    private func click(_ rt: Runtime<GalleryState>, _ key: String, at t: Double) throws {
        let p = try center(rt, key)
        rt.pointerMove(to: p, at: t)
        rt.pointerDown(at: p, at: t)
        rt.pointerUp(at: p, at: t)
        rt.frame(at: t)
    }

    @Test("explorer_renders_sidebar_toolbar_and_switches_stories")
    func explorerRendersSidebarToolbarAndSwitchesStories() throws {
        let rt = explorerRuntime()
        #expect(rt.element(byKey: "explorer-topbar") != nil, "topbar mounts in explorer mode")
        #expect(rt.element(byKey: "explorer-sidebar") != nil, "sidebar mounts in explorer mode")
        #expect(rt.element(byKey: "explorer-story-all") != nil, "All stories row mounts")
        #expect(duplicatePaths(rt).isEmpty, "no duplicate keys in explorer index: \(duplicatePaths(rt))")

        // Filter to button variants and click the story row in the sidebar.
        rt.update { s, _ in s.search = TextEdit("button variants") }
        for i in 1...3 {
            rt.frame(at: Double(i) / 60.0)
        }
        try click(rt, "explorer-story-ui-button--variants", at: 0.1)
        #expect(rt.state.story == "ui-button--variants")
        #expect(rt.element(byKey: "explorer-story-header") != nil, "single-story header mounts")
        #expect(duplicatePaths(rt).isEmpty, "no duplicate keys on isolated story")

        // Step to next story and return to All stories.
        try click(rt, "explorer-next", at: 0.2)
        #expect(rt.state.story != "ui-button--variants")
        #expect(rt.state.story != "index")

        try click(rt, "explorer-back-all", at: 0.3)
        #expect(rt.state.story == "index")
    }

    @Test("explorer_filters_and_switches_appearance_and_kit")
    func explorerFiltersAndSwitchesAppearanceAndKit() throws {
        let buttonHits = GalleryExplorer.filteredStories("button")
        #expect(buttonHits.contains("ui-button--variants"))
        #expect(!buttonHits.contains("rune-diff--custom"))

        let rt = explorerRuntime()
        rt.update { s, _ in
            s.appearance = .light
            GalleryExplorer.ThemeChoice.neutral.apply(&s)
        }
        rt.frame(at: 0)
        #expect(!rt.state.appearance.resolve(true), "Light override ignores dark system theme")
        #expect(rt.state.neutral && !rt.state.palette)

        rt.update { s, _ in
            s.appearance = .dark
            GalleryExplorer.ThemeChoice.palette.apply(&s)
        }
        rt.frame(at: 0)
        #expect(rt.state.appearance.resolve(false), "Dark override ignores light system theme")
        #expect(!rt.state.neutral && rt.state.palette)
        #expect(duplicatePaths(rt).isEmpty, "no duplicate keys after switching kit")

        // Toggle sidebar collapsed and back open.
        try click(rt, "explorer-sidebar-toggle", at: 0.1)
        #expect(!rt.state.sidebarOpen)
        #expect(rt.element(byKey: "explorer-sidebar") == nil)

        try click(rt, "explorer-sidebar-toggle", at: 0.2)
        #expect(rt.state.sidebarOpen)
        #expect(rt.element(byKey: "explorer-sidebar") != nil)
    }

    @Test("Explorer helpers: labels, stepping wraps, --explorer flag, app defaults")
    func explorerHelpers() {
        #expect(GalleryExplorer.formatStoryLabel("ui-button--variants") == "button · variants")
        #expect(GalleryExplorer.formatStoryLabel("components-file-icon--samples") == "file icon · samples")
        #expect(GalleryExplorer.formatStoryLabel("motion-focus-modal") == "motion focus modal")
        #expect(GalleryExplorer.filteredStories("  ").count == galleryStories.count)
        #expect(GalleryExplorer.filteredStories("zzz-no-match").isEmpty)
        #expect(GalleryExplorer.Appearance.fromIndex(2) == .dark)
        #expect(GalleryExplorer.ThemeChoice.fromIndex(9) == .openCode)

        var s = GalleryState()
        GalleryExplorer.stepStory(&s, -1)
        #expect(s.story == galleryStories.last?.id)
        GalleryExplorer.stepStory(&s, 1)
        #expect(s.story == galleryStories.first?.id)
        GalleryExplorer.selectStory(&s, "index")
        #expect(s.story == "index" && s.open == nil)

        #expect(GalleryState.initFromArgs(["rune-kit-gallery", "--explorer"]).explorer)
        let plain = GalleryState.initFromArgs(["rune-kit-gallery"])
        #expect(!plain.explorer && plain.sidebarOpen && plain.appearance == .system && plain.search.text.isEmpty)
    }

    @Test("rune-number-field--scrub renders X/Y/Z fields seeded 12.5 / -4 / 1")
    func numberFieldScrubStory() throws {
        let ids = galleryStories.map(\.id)
        let field = try #require(ids.firstIndex(of: "ui-field--invalid"))
        #expect(ids[field + 1] == "rune-number-field--scrub")
        var state = GalleryState()
        #expect(state.scrubXyz.map(\.value) == [12.5, -4.0, 1.0])
        applyStorySetup(&state, storyId: "rune-number-field--scrub")
        let rt = Runtime(state: state, viewport: Vec2(720, 480), pixelScale: 1, systemDark: true, view: galleryView)
        rt.frame(at: 0)
        for key in ["scrub-x", "scrub-y", "scrub-z", "nf-scrub-status"] {
            #expect(rt.element(byKey: key) != nil, "\(key) mounts")
        }
        #expect(duplicatePaths(rt).isEmpty)
    }

    @Test("rune-tree--checkboxes reports tri-state folders and resets on story setup")
    func treeCheckboxesStory() throws {
        let ids = galleryStories.map(\.id)
        let lazy = try #require(ids.firstIndex(of: "rune-tree--lazy-branches"))
        #expect(ids[lazy + 1] == "rune-tree--checkboxes")

        var state = GalleryState()
        state.checkboxChecked.removeAll()
        applyStorySetup(&state, storyId: "rune-tree--checkboxes")
        #expect(state.checkboxChecked == galleryCheckboxChecked())
        let rt = Runtime(state: state, viewport: Vec2(720, 480), pixelScale: 1, systemDark: true, view: galleryView)
        rt.frame(at: 0)
        #expect(duplicatePaths(rt).isEmpty)
        let items = rt.elements().filter { $0.role == .treeItem }
        #expect(items.count >= 9, "src + tests expanded rows mount, got \(items.count)")
        func checked(_ id: String) -> ElementInfo? { items.first { $0.key == id } }
        #expect(checked("src")?.checked == .mixed, "src is partly checked")
        #expect(checked("tests")?.checked == .trueState, "tests is fully checked")
        #expect(checked("docs")?.checked == .falseState, "docs is unchecked")
        #expect(checked("src/tree.rs")?.checked == .falseState)
        #expect(checked("Cargo.toml")?.checked == .trueState)
    }
}
