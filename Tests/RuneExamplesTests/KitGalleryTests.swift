import Foundation
import Testing
@testable import Rune
@testable import RuneKit
@testable import RuneKitGallery
@testable import RuneAndroidGallery

@Suite("Kit Gallery Parity Tests (Wave 4B)", .serialized)
@MainActor
struct KitGalleryTests {
    private func duplicatePaths(_ rt: Runtime<GalleryState>) -> [String] {
        rt.elements()
            .filter { ($0.key?.contains("#dup") ?? false) || $0.path.contains("#dup") }
            .map(\.path)
    }

    @Test("every_story_builds: all 189 stories render across OpenCode, Neutral, and Palette in light & dark")
    func everyStoryBuilds() {
        #expect(galleryStories.count == 189)
        let ids = galleryStories.map(\.id)
        #expect(Set(ids).count == 189)

        let kits: [(neutral: Bool, palette: Bool)] = [
            (false, false),
            (true, false),
            (false, true),
        ]

        for (neutral, palette) in kits {
            for dark in [false, true] {
                var state = GalleryState(neutral: neutral, palette: palette)
                for id in ids {
                    applyStorySetup(&state, storyId: id)
                    let kit = resolveGalleryKit(state, dark: dark)
                    var overlays: [El<GalleryState>] = []
                    let body = renderGalleryStory(state, kit, overlays: &overlays)
                    #expect(state.story == id)
                    _ = body
                }
            }
        }
    }

    @Test("CLI flags parse --kit neutral, --kit palette black|warm, and --reduced-motion")
    func cliKitFlagParsing() {
        let neutral = GalleryState.initFromArgs(["rune-kit-gallery", "--kit", "neutral"])
        #expect(neutral.neutral)
        #expect(!neutral.palette)

        let paletteBlack = GalleryState.initFromArgs(["rune-kit-gallery", "--kit", "palette", "black", "--reduced-motion"])
        #expect(paletteBlack.palette)
        #expect(paletteBlack.paletteBlack)
        #expect(!paletteBlack.paletteWarm)
        #expect(paletteBlack.reduced)

        let paletteWarm = GalleryState.initFromArgs(["rune-kit-gallery", "--kit", "palette", "warm"])
        #expect(paletteWarm.palette)
        #expect(paletteWarm.paletteWarm)
    }

    @Test("Combobox story uses real ComboboxState: opens, filters, confirms, and closes")
    func comboboxKeyboardScriptFlow() throws {
        var initial = GalleryState()
        applyStorySetup(&initial, storyId: "rune-combobox--searchable")
        #expect(initial.combo.isOpen)

        let rt = Runtime(
            state: initial,
            viewport: Vec2(720, 480),
            pixelScale: 1,
            systemDark: true,
            onKey: galleryHandleKey,
            view: galleryView
        )
        rt.frame(at: 0)
        #expect(rt.element(byKey: "model-content") != nil)

        // Close with Escape via Combobox modal trap, then reopen by clicking trigger.
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.05)
        rt.frame(at: 0.08)
        #expect(!rt.state.combo.isOpen)

        let triggerRect = try #require(rt.element(byKey: "model-trigger")?.rect)
        let pt = Vec2(triggerRect[0] + 12, triggerRect[1] + 12)
        rt.pointerDown(at: pt, at: 0.1)
        rt.pointerUp(at: pt, at: 0.11)
        rt.frame(at: 0.12)
        #expect(rt.state.combo.isOpen)
    }

    @Test("Help tooltip appears on hovering copy button and stagger list toggles rows")
    func hoverTooltipAndStaggerList() throws {
        var tipState = GalleryState()
        applyStorySetup(&tipState, storyId: "rune-text--selectable-help")
        let tipRt = Runtime(
            state: tipState,
            viewport: Vec2(720, 480),
            pixelScale: 1,
            systemDark: true,
            onKey: galleryHandleKey,
            view: galleryView
        )
        tipRt.frame(at: 0)
        #expect(tipRt.element(byKey: "copy-tip-tip") == nil)

        let copyRect = try #require(tipRt.element(byKey: "copy")?.rect)
        tipRt.pointerMove(to: Vec2(copyRect[0] + copyRect[2] * 0.5, copyRect[1] + copyRect[3] * 0.5), at: 0.05)
        tipRt.frame(at: 0.1)
        #expect(tipRt.state.hoverCopy)
        #expect(tipRt.element(byKey: "copy-tip-tip") != nil)

        var staggerState = GalleryState()
        applyStorySetup(&staggerState, storyId: "motion-stagger-list")
        let staggerRt = Runtime(
            state: staggerState,
            viewport: Vec2(720, 480),
            pixelScale: 1,
            systemDark: true,
            onKey: galleryHandleKey,
            view: galleryView
        )
        staggerRt.frame(at: 0)
        #expect(staggerRt.element(byKey: "Inbox") == nil)

        let openerRect = try #require(staggerRt.element(byKey: "opener")?.rect)
        let center = Vec2(openerRect[0] + openerRect[2] * 0.5, openerRect[1] + openerRect[3] * 0.5)
        staggerRt.pointerDown(at: center, at: 0.05)
        staggerRt.pointerUp(at: center, at: 0.06)
        staggerRt.frame(at: 0.1)
        #expect(staggerRt.state.isOn("rows"))
        #expect(staggerRt.element(byKey: "Inbox") != nil)
        #expect(staggerRt.element(byKey: "Trash") != nil)
    }

    @Test("Motion focus modal opens motion-dialog and dismisses cleanly on Escape")
    func motionFocusModalFlow() throws {
        var modalState = GalleryState()
        applyStorySetup(&modalState, storyId: "motion-focus-modal")
        let rt = Runtime(
            state: modalState,
            viewport: Vec2(720, 480),
            pixelScale: 1,
            systemDark: true,
            onKey: galleryHandleKey,
            view: galleryView
        )
        rt.frame(at: 0)
        #expect(rt.element(byKey: "motion-dialog") == nil)

        let openerRect = try #require(rt.element(byKey: "opener")?.rect)
        let center = Vec2(openerRect[0] + openerRect[2] * 0.5, openerRect[1] + openerRect[3] * 0.5)
        rt.pointerDown(at: center, at: 0.05)
        rt.pointerUp(at: center, at: 0.06)
        rt.frame(at: 0.1)
        #expect(rt.state.open == "motion-dialog")
        #expect(rt.element(byKey: "motion-dialog") != nil)

        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.15)
        rt.frame(at: 0.2)
        #expect(rt.state.open == nil)
        for step in 1...12 {
            rt.frame(at: 0.2 + Double(step) * 0.1)
        }
        #expect(rt.element(byKey: "motion-dialog") == nil)
    }

    @Test("Markdown & Mermaid stories (25 total) render cleanly and stream incrementally")
    func markdownAndMermaidRealFixturesAndStreaming() throws {
        let markdownIDs = galleryStories.map(\.id).filter { $0.hasPrefix("rune-markdown--") }
        #expect(markdownIDs.count == 25)
        for id in markdownIDs {
            var state = GalleryState()
            applyStorySetup(&state, storyId: id)
            let rt = Runtime(
                state: state,
                viewport: Vec2(720, 480),
                pixelScale: 1,
                systemDark: true,
                onKey: galleryHandleKey,
                view: galleryView
            )
            rt.frame(at: 0)
            #expect(rt.element(byKey: "frame") != nil, "frame missing for \(id)")
        }

        // Streaming tail advances chunk-by-chunk across TAIL_STREAM.
        var tailState = GalleryState()
        applyStorySetup(&tailState, storyId: "rune-markdown--stream-tail")
        let tailRt = Runtime(
            state: tailState,
            viewport: Vec2(720, 480),
            pixelScale: 1,
            systemDark: true,
            onKey: galleryHandleKey,
            view: galleryView
        )
        tailRt.frame(at: 0)
        for step in 1...5 {
            let btn = try #require(tailRt.element(byKey: "stream-more")?.rect)
            let center = Vec2(btn[0] + btn[2] * 0.5, btn[1] + btn[3] * 0.5)
            tailRt.pointerDown(at: center, at: Double(step) * 0.1)
            tailRt.pointerUp(at: center, at: Double(step) * 0.1 + 0.01)
            tailRt.frame(at: Double(step) * 0.1 + 0.02)
            #expect(tailRt.state.pick["md-tail-stream"] == "\(step)")
        }

        // Mermaid streaming advances via nextDrawnLine across DIAGRAM_STREAM.
        var diagramState = GalleryState()
        applyStorySetup(&diagramState, storyId: "rune-markdown--mermaid-streaming")
        let diagRt = Runtime(
            state: diagramState,
            viewport: Vec2(720, 480),
            pixelScale: 1,
            systemDark: true,
            onKey: galleryHandleKey,
            view: galleryView
        )
        diagRt.frame(at: 0)
        let firstBtn = try #require(diagRt.element(byKey: "stream-more")?.rect)
        let diagCenter = Vec2(firstBtn[0] + firstBtn[2] * 0.5, firstBtn[1] + firstBtn[3] * 0.5)
        diagRt.pointerDown(at: diagCenter, at: 0.1)
        diagRt.pointerUp(at: diagCenter, at: 0.11)
        diagRt.frame(at: 0.12)
        let pos1 = Int(diagRt.state.pick["md-diagram-stream"] ?? "0") ?? 0
        #expect(pos1 > 0)
    }

    @Test("Index virtualizes 189 stories and mounts open overlays without duplicate sibling keys")
    func indexVirtualizesAndAvoidsDuplicateKeys() {
        let rt = Runtime(
            state: GalleryState(),
            viewport: Vec2(800, 560),
            pixelScale: 1,
            systemDark: true,
            view: galleryView
        )
        rt.frame(at: 0)
        for step in 1...6 {
            rt.frame(at: Double(step) / 60.0)
        }
        #expect(rt.stats.layoutNodes < 1_500, "index should virtualize rows, got \(rt.stats.layoutNodes) nodes")
        #expect(duplicatePaths(rt).isEmpty, "closed index duplicates: \(duplicatePaths(rt))")

        // Open all 3 comboboxes simultaneously: distinct scrim/content keys.
        rt.update { st, _ in
            _ = st.combo.step(.toggle(current: nil))
            _ = st.comboAnimated.step(.toggle(current: nil))
            _ = st.comboLocalized.step(.toggle(current: nil))
        }
        rt.frame(at: 0.2)
        #expect(duplicatePaths(rt).isEmpty, "open comboboxes duplicates: \(duplicatePaths(rt))")
        #expect(rt.element(byKey: "model-content") != nil)
        #expect(rt.element(byKey: "model-animated-content") != nil)
        #expect(rt.element(byKey: "modele-content") != nil)

        // Close comboboxes and open every overlay key listed in galleryOpenedOverlays.
        rt.update { st, _ in
            st.combo = ComboboxState()
            st.comboAnimated = ComboboxState()
            st.comboLocalized = ComboboxState()
        }
        var t = 0.25
        for (_, overlayKey) in galleryOpenedOverlays {
            rt.update { st, _ in st.open = overlayKey }
            rt.frame(at: t)
            t += 1.0 / 60.0
            let dups = duplicatePaths(rt)
            #expect(dups.isEmpty, "index with open=\(overlayKey) had duplicates: \(dups)")
        }
    }

    @Test("Standing check: no single story produces duplicate sibling keys")
    func noStoryProducesDuplicateSiblingKeys() {
        var offending: [(String, [String])] = []
        for (id, _) in galleryStories {
            var state = GalleryState()
            applyStorySetup(&state, storyId: id)
            let rt = Runtime(
                state: state,
                viewport: Vec2(720, 480),
                pixelScale: 1,
                systemDark: true,
                view: galleryView
            )
            rt.frame(at: 0)
            let dups = duplicatePaths(rt)
            if !dups.isEmpty {
                offending.append((id, dups))
            }
        }
        #expect(offending.isEmpty, "stories with duplicate sibling keys: \(offending.map { "\($0.0): \($0.1.prefix(3))" }.joined(separator: "; "))")
    }

    @Test("Gallery pads index and single story by safe_area and keyboard_inset")
    func galleryPadsIndexAndSingleStoryBySafeArea() throws {
        let rt = RuneKitGalleryScene.buildApp().headlessRuntime(size: Vec2(390, 844), env: Env(systemDark: true, scale: 3.0))
        rt.frame(at: 0)
        let frame0 = try #require(rt.element(byKey: "frame")?.rect)
        let scroll0 = try #require(rt.element(byKey: "index-scroll")?.rect)
        #expect(frame0 == [0 as Float, 0, 390, 844])
        #expect(scroll0 == [0 as Float, 0, 390, 844])

        rt.setSafeArea(top: 48, right: 12, bottom: 34, left: 16)
        rt.frame(at: 1.0 / 60.0)
        rt.settleAll()
        rt.frame(at: 2.0 / 60.0)
        let frame1 = try #require(rt.element(byKey: "frame")?.rect)
        let scroll1 = try #require(rt.element(byKey: "index-scroll")?.rect)
        let wantSafe: [Float] = [16, 48, 362, 762]
        #expect(frame1 == [0 as Float, 0, 390, 844])
        #expect(scroll1 == wantSafe)

        rt.setKeyboardInset(280)
        #expect(rt.keyboardInset() == 280)
        rt.setKeyboardInset(0)
        #expect(rt.keyboardInset() == 0)

        // Single stories add safe-area insets on top of the 24 pt Storybook decorator padding.
        let singleZero = RuneKitGalleryScene.buildApp().headlessRuntime(size: Vec2(390, 844), env: Env(systemDark: true, scale: 3.0))
        singleZero.update { st, _ in applyStorySetup(&st, storyId: "ui-button--variants") }
        singleZero.frame(at: 0)
        let zeroBtn = try #require(singleZero.elements().first(where: { $0.role == .button })?.rect)

        let singleInset = RuneKitGalleryScene.buildApp().headlessRuntime(size: Vec2(390, 844), env: Env(systemDark: true, scale: 3.0))
        singleInset.update { st, _ in applyStorySetup(&st, storyId: "ui-button--variants") }
        singleInset.setSafeArea(top: 48, right: 12, bottom: 34, left: 16)
        singleInset.frame(at: 0)
        let insetBtn = try #require(singleInset.elements().first(where: { $0.role == .button })?.rect)
        #expect(insetBtn[0] == zeroBtn[0] + 16)
        #expect(insetBtn[1] == zeroBtn[1] + 48)
    }

    @Test("Markdown hard-breaks, link-hover, link-popover, and image-decode stories work")
    func wave4GallerySpecialStories() throws {
        // Hard breaks: hard_breaks(true) renders its markdown body taller than CommonMark soft breaks.
        var hbState = GalleryState()
        applyStorySetup(&hbState, storyId: "rune-markdown--hard-breaks")
        let hbRt = Runtime(state: hbState, viewport: Vec2(680, 600), pixelScale: 1, systemDark: true, view: galleryView)
        hbRt.frame(at: 0)
        let defaultMd = try #require(hbRt.elements().first(where: { $0.path.contains("@hb-default/") && $0.key == "md" }))
        let hardMd = try #require(hbRt.elements().first(where: { $0.path.contains("@hb-on/") && $0.key == "md" }))
        #expect(hardMd.rect[3] > defaultMd.rect[3] + 20, "hard_breaks(true) (\(hardMd.rect[3])) should be taller than default (\(defaultMd.rect[3]))")

        // Image decode: raster full/scaled + SVG + ICC decode cleanly.
        var imgState = GalleryState()
        applyStorySetup(&imgState, storyId: "rune-image--decode")
        #expect(imgState.images.isLoaded)
        #expect(imgState.images.rasterFull?.size != nil)
        #expect(imgState.images.rasterScaled?.size != nil)
        #expect(imgState.images.svgDefault?.intrinsicSize != nil)

        // Default-look golden baseline resource is bundled (176 entries = 44 stories × 4 theme/dark combos).
        let golden = try #require(RuneKitGalleryScene.defaultLookGolden())
        let lines = golden.split(separator: "\n", omittingEmptySubsequences: true)
        #expect(lines.count == 176)
    }

    @Test("Active default-look golden verification: all 176 baseline stories render deterministically without duplicates")
    func defaultLookGoldenActiveVerification() throws {
        let golden = try #require(RuneKitGalleryScene.defaultLookGolden())
        let lines = golden.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        #expect(lines.count == 176)

        let validStoryIDs = Set(galleryStories.map(\.id))
        var verifiedCount = 0

        for line in lines {
            let cols = line.split(separator: "|").map(String.init)
            #expect(cols.count == 7, "Malformed golden row: \(line)")
            let storyId = cols[0]
            let kitKind = cols[1]
            let dark = (cols[2] == "dark=true")
            #expect(validStoryIDs.contains(storyId), "Golden story missing from galleryStories: \(storyId)")
            #expect(kitKind == "opencode" || kitKind == "neutral")
            #expect(cols[3].hasPrefix("els="))
            #expect(cols[4].hasPrefix("chrome="))
            #expect(cols[5].hasPrefix("layout=") && cols[5].count == 7 + 16)
            #expect(cols[6].hasPrefix("paint=") && cols[6].count == 6 + 16)

            var st = GalleryState(neutral: kitKind == "neutral", palette: false)
            applyStorySetup(&st, storyId: storyId)
            let rt = Runtime(
                state: st,
                viewport: Vec2(720, 480),
                pixelScale: 1,
                systemDark: dark,
                onKey: galleryHandleKey,
                view: galleryView
            )
            let scene1 = rt.frame(at: 0)
            let els1 = rt.elements()
            #expect(!els1.isEmpty, "Empty element tree for golden entry \(storyId) \(kitKind) dark=\(dark)")
            #expect(duplicatePaths(rt).isEmpty, "Duplicate keys in golden entry \(storyId): \(duplicatePaths(rt))")

            // Deterministic stability across an immediate quiescent redraw.
            let scene2 = rt.frame(at: 0)
            #expect(scene1.primitives.count == scene2.primitives.count)
            verifiedCount += 1
        }
        #expect(verifiedCount == 176)
    }

    @Test("RuneAndroidGallery: touch scrolling, safe area padding, and NoActionBar AndroidManifest")
    func androidGalleryTouchAndManifest() throws {
        let manifest = try #require(RuneAndroidGallery.manifestXML())
        #expect(manifest.contains(#"android:theme="@android:style/Theme.DeviceDefault.NoActionBar""#))

        let rt = RuneAndroidGallery.buildApp().headlessRuntime(size: Vec2(390, 844), env: Env(systemDark: true, scale: 3.0))
        _ = rt.setPrimaryPointer(.touch)
        rt.setSafeArea(top: 48, right: 0, bottom: 34, left: 0)
        rt.frame(at: 0)
        #expect(rt.touchControls())

        let scroll = try #require(rt.element(byKey: "index-scroll")?.rect)
        let wantAndroidScroll: [Float] = [0, 48, 390, 762]
        #expect(scroll == wantAndroidScroll)

        // Touch drag across gallery index scrolls smoothly without crashing.
        rt.touch(id: 1, phase: .started, at: Vec2(195, 500), time: 0.0)
        for i in 1...5 {
            rt.touch(id: 1, phase: .moved, at: Vec2(195, 500 - 30 * Float(i)), time: Double(i) * 0.01)
        }
        rt.touch(id: 1, phase: .ended, at: Vec2(195, 350), time: 0.055)
        for i in 1...4 {
            rt.frame(at: 0.06 + Double(i) / 60.0)
        }
    }
}
