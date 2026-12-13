import Testing
@testable import Rune

@Suite("Playground host, stages and test API")
struct PlaygroundStoryContractTests {
    private struct Card {
        var count = 0
        var clock = sceneClock()
    }

    private func cardView(_ card: Card, _ cx: inout Cx<Card>) -> El<Card> {
        text("\(card.count) \(cx.systemDark ? "dark" : "light")").key("card")
    }

    private func runtime(_ host: Playground<Int>) -> Runtime<Int> {
        App<Int>("Cards", size: Vec2(1_024, 720), init: { 7 }) { count, cx in
            text("\(count) \(cx.systemDark ? "dark" : "light")").key("scene")
        }
        .scene("Settings/Main") { value, _ in value = 42 }
        .playground(host)
        .headlessRuntime(size: Vec2(1_024, 720), env: Env(systemDark: false, scale: 2))
    }

    @Test func listingStoriesDoesNotMountOrSelectAndReplayKeepsItsDeclaredLabel() throws {
        var mounts = 0
        let story = Story(path: "Cards/Row", {
            mounts += 1
            return Card()
        }, cardView)
        .variant("Small") { $0.count = 1 }
        .trigger("b", "Bump") { value, _ in value.count += 1 }
        .trigger("r", "Recreate") { _, _ in }
        let host = Playground<Int>().enabled(true)
            .story(story)
            .stage("Main", .scroll)
            .stage("Main", .fill)
            .sideReal("Main") { _, _, _ in text("Preview") }
            .sideKeys("Main", view: { _, _, _ in text("Controls") }, key: { value, event, _ in
                guard event.key == .arrowUp else { return false }
                value += 1
                return true
            })
        let rt = runtime(host)
        let live = try #require(rt.playgroundLive)
        let selected = live.selected
        let manifest = live.storyManifest()
        #expect(!live.isOpen && live.selected == selected && mounts == 0)
        let row = try #require(manifest.first { $0["name"] as? String == "Row" })
        #expect(row["variants"] as? [String] == ["Small"])
        #expect(row["triggers"] as? [[String]] == [["r", "Recreate"], ["b", "Bump"]])
        let main = try #require(manifest.first { $0["name"] as? String == "Main" })
        #expect(main["layout"] as? String == "fill")
        #expect(main["sideKeys"] as? Bool == true)
        #expect(main["hasTriggers"] as? Bool == false)
        #expect(main["triggers"] as? [[String]] == [["r", "Replay"]])
        try rt.openPlayground(at: "Main")
        var tx = Tx()
        let consumed = live.dispatchSideKey(KeyEvent(key: .arrowUp), tx: &tx)
        #expect(consumed && rt.playgroundState(as: Int.self) == 43)
        try rt.openPlayground(at: "Cards/Row")
        _ = live.storyManifest()
        #expect(mounts == 1)
        #expect(rt.playgroundState(as: Card.self)?.count == 1)
    }

    @Test func filtersMatchEveryWordAcrossASCIIAndUnicodePaths() throws {
        let host = Playground<Int>().enabled(true)
        for path in ["Lists/Controls/Browse 1F", "Lists/Controls/Café", "Lists/Labels/Cafe"] {
            host.story(Story(path: path, { Card() }, cardView))
        }
        let rt = runtime(host)
        let live = try #require(rt.playgroundLive)
        let first = try #require(live.findStory("Browse 1F"))
        let cases: [(String, [String])] = [
            ("1f   BROwSe", ["Browse 1F"]),
            ("CTRL", []),
            ("  CaF\tLiSts ", ["Café", "Cafe"]),
            ("CAFÉ", ["Café"]),
            ("Lists/Labels", ["Cafe"]),
            (String(repeating: "x", count: 200), []),
        ]
        for (query, names) in cases {
            live.controls.filter = TextEdit(query)
            let found = live.order.filter { live.matches($0) }.map { live.name(of: $0) }
            #expect(found == names)
            #expect(live.countIn("Lists") == names.count)
        }
        live.controls.filter = TextEdit("CAFÉ")
        let (rows, counts) = live.rowsWithCounts()
        #expect(rows.contains(.header(group: "Lists/Controls", first: first, depth: 1)))
        #expect(counts["Lists/Controls"] == 1)
        #expect(PlaygroundTreeRow.countKey(first: first, depth: 1) == "playground-count-\(first)-1")
    }

    @Test func transactionAndKeycapsFoldOnlyASCIITriggerLetters() throws {
        let story = Story(path: "Unicode", { Card() }, cardView)
            .trigger("É", "Upper") { card, _ in card.count += 10 }
            .trigger("é", "Lower") { card, _ in card.count += 1 }
            .trigger("a", "ASCII") { card, _ in card.count += 100 }
        let rt = runtime(Playground<Int>().enabled(true).story(story))
        try rt.openPlayground(at: "Unicode")
        rt.update { _, tx in
            tx.playgroundTrigger("É")
            tx.playgroundTrigger("A")
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0)
        #expect(rt.playgroundState(as: Card.self)?.count == 110)
        try rt.playgroundTrigger("é")
        #expect(rt.playgroundState(as: Card.self)?.count == 111)
        #expect(PlaygroundViewTokens.triggerCap("é") == "é")
        #expect(PlaygroundViewTokens.triggerCap("a") == "A")
        #expect(PlaygroundViewTokens.triggerCap(" ") == "Space")
    }

    @Test func directStoriesKeepTheirPositionAmongSubgroups() throws {
        let pg = Playground<Int>().enabled(true).groupOrder(["Cards"])
        for path in ["Cards/First", "Cards/Inside/A", "Cards/Last", "Cards/Inside/B"] {
            pg.story(Story(path: path, { path }) { name, _ in text(name).key("name") })
        }
        let rt = runtime(pg)
        try rt.openPlayground(at: "First")
        let gallery = try #require(rt.playgroundLive)
        let expected = ["Cards/First", "Cards/Inside/A", "Cards/Inside/B", "Cards/Last", "Settings/Main"]
        #expect(gallery.order.map { gallery.path(of: $0) } == expected)
        #expect(gallery.path(of: Int.min).isEmpty)
        #expect(gallery.path(of: Int.max).isEmpty)
        for (step, story) in expected.dropFirst().enumerated() {
            _ = rt.keyDown(KeyEvent(key: .text("j")), at: rt.currentTime)
            _ = rt.frame(at: Double(step + 1) / 60)
            #expect(gallery.path(of: gallery.selected) == story)
        }
    }

    @Test func environmentFollowsAppearanceForEveryStageAndLivePagesKeepRealState() throws {
        let pg = Playground<Int>().enabled(true)
            .dark { $0 == 7 }
            .story(Story(path: "Card", { Card() }, cardView))
            .page("Live") { count, cx in
                text("\(count) \(cx.systemDark ? "dark" : "light")").key("live")
            }
        let rt = runtime(pg)
        #expect(rt.playgroundEnv() == nil)
        try rt.openPlayground(at: "Main")
        #expect(rt.playgroundEnv() == Env(systemDark: true, scale: 2))
        #expect(rt.playgroundElement("scene")?.text == "42 dark")
        #expect(rt.playgroundState(as: Card.self) == nil)
        #expect(rt.playgroundState(as: Int.self) == 42)
        rt.playgroundLive?.enqueue(.dark(false))
        _ = rt.frame(at: 0)
        #expect(rt.playgroundEnv() == Env(systemDark: false, scale: 2))
        #expect(rt.playgroundElement("scene")?.text == "42 light")

        try rt.openPlayground(at: "Card")
        #expect(rt.playgroundElement("card")?.text == "0 light")
        #expect(rt.playgroundState(as: Int.self) == nil)
        rt.playgroundLive?.enqueue(.dark(true))
        _ = rt.frame(at: 0)
        #expect(rt.playgroundElement("card")?.text == "0 dark")
        try rt.openPlayground(at: "Live")
        #expect(rt.playgroundEnv() == Env(systemDark: true, scale: 2))
        #expect(rt.playgroundElement("live")?.text == "7 dark")
        #expect(rt.playgroundElement("playground-side") == nil)
        #expect(rt.playgroundState(as: Int.self) == nil)
        #expect(rt.state == 7 && !rt.systemDark)
        rt.closePlayground()
        #expect(rt.playgroundEnv() == nil)
        #expect(rt.playgroundElement("live") == nil)
    }

    @Test func openingAnExistingStoryPreservesItsStateUntilAReplayOrExplicitVariant() throws {
        let pg = Playground<Int>().enabled(true)
            .story(Story(path: "Components/Count", { Card() }, cardView)
                .variant("First") { $0.count = 1 }
                .variant("Other") { $0.count = 10 }
                .trigger("B", "Bump") { card, _ in card.count += 1 })
        let rt = runtime(pg)
        _ = rt.frame(at: 3)
        try rt.openPlayground(at: "Count")
        let initial = try #require(rt.playgroundState(as: Card.self))
        #expect(initial.count == 1)
        #expect(initial.clock == SceneClock(now: 3, dt: 1.0 / 60.0))
        try rt.playgroundTrigger("b")
        _ = rt.frame(at: 4)
        try rt.openPlayground(at: "components-count")
        #expect(rt.playgroundState(as: Card.self)?.count == 2)
        try rt.openPlayground(at: "Main")
        try rt.openPlayground(at: "COUNT")
        #expect(rt.playgroundState(as: Card.self)?.count == 2)
        try rt.openPlayground(variant: "other")
        #expect(rt.playgroundState(as: Card.self)?.count == 10)
        #expect(rt.playgroundState(as: Card.self)?.clock.now == 4)
        try rt.playgroundTrigger("B")
        try rt.openPlayground(at: "Count", variant: "2")
        #expect(rt.playgroundState(as: Card.self)?.count == 10)
        try rt.playgroundTrigger("b")
        try rt.playgroundTrigger("R")
        #expect(rt.playgroundState(as: Card.self)?.count == 10)
        rt.closePlayground()
        try rt.openPlayground(at: "Count")
        #expect(rt.playgroundState(as: Card.self)?.count == 1)
    }

    @Test func overlayUsesItsSpecViewAndSupportsFreshPreviewStateAndSideReplacement() throws {
        let overlay = OverlaySpec(name: "Card", size: Vec2(312, 54), makeState: { Card(count: 7) }, view: cardView)
        let stage: Playground<Int>.Stage = .center
        let story = Story.overlay("HUD/Banner", overlay) { Card(count: 8) }
            .stage(stage)
            .sideKeys(view: { _, _, _ in text("Old") }, key: { _, _, _ in true })
            .side { _, _ in text("Current").key("side-current") }
        #expect(story.sideKeysHook == nil)
        #expect(story.stageFrame == overlay.size)
        #expect(story.stage(.fill, nil).stageFrame == nil)
        #expect(Story.overlay("Default", overlay).makeState().count == 7)
        let rt = runtime(Playground<Int>().enabled(true).story(story))
        try rt.openPlayground(at: "HUD/Banner")
        let card = try #require(rt.playgroundElement("card"))
        #expect(card.rect[2] == 312 && card.rect[3] == 54)
        #expect(rt.playgroundState(as: Card.self)?.count == 8)
        #expect(rt.element(byKey: "side-current") != nil)
        #expect(rt.playgroundLive?.currentPage?.isOverlay == true)
    }

    @Test func legacyAttachmentsDoNotDuplicateOrDisappearWhenThePageIsRegistered() throws {
        let pg = Playground<Int>().enabled(true)
            .trigger("Legacy", key: "b", label: "Before") { state, _ in state += 1 }
            .variant("Legacy", name: "One") { $0 = 1 }
            .story(PlaygroundStory(path: "Legacy", makeState: { 0 }) { state, _, _ in
                text("\(state)").key("legacy")
            })
            .trigger("Legacy", key: "a", label: "After") { state, _ in state *= 2 }
            .variant("Legacy", name: "Two") { $0 = 2 }
        let rt = runtime(pg)
        try rt.openPlayground(at: "Legacy", variant: "2")
        #expect(rt.playgroundLive?.variants() == ["One", "Two"])
        #expect(rt.playgroundLive?.triggers().map(\.key) == ["r", "b", "a"])
        try rt.playgroundTrigger("b")
        try rt.playgroundTrigger("A")
        #expect(rt.playgroundElement("legacy")?.text == "6")
        #expect(rt.state == 7)
    }

    @Test func sceneStepAndKeyboardOwnershipSurviveSelectionChanges() throws {
        let bump: Playground<Int>.Step = { value, play in
            value += 1
            play.after(0.25) { value, _ in value += 2 }
        }
        let pg = Playground<Int>().enabled(true)
            .trigger("Settings/Main", "b", "Bump", bump)
            .sideKeys("Main", view: { _, _, _ in text("Controls") }, key: { _, _, _ in false })
            .story(Story(path: "Rows/Idle", { Card() }, cardView))
        let rt = runtime(pg)
        let live = try #require(rt.playgroundLive)
        let index = try #require(live.findStory("Idle"))
        live.enqueue(.select(index))
        _ = rt.frame(at: 0)
        #expect(!live.isOpen && live.selected == index)
        #expect(rt.playgroundState(as: Card.self) == nil)
        try rt.openPlayground(at: "Main")
        try rt.playgroundTrigger("B")
        #expect(rt.playgroundState(as: Int.self) == 43)
        _ = rt.frame(at: 0.25)
        #expect(rt.playgroundState(as: Int.self) == 45)
        try rt.openPlayground(at: "Main")
        #expect(rt.playgroundState(as: Int.self) == 42)
        live.enqueue([.dark(true), .variant(0), .replay])
        #expect(live.pendingReplaysOnly)
        live.enqueue(.select(index))
        #expect(!live.pendingReplaysOnly)
    }

    @Test func aNumericVariantOnAnUnversionedPageReportsTheLookupWithoutMovingSelection() throws {
        let host = Playground<Int>().enabled(true)
            .story(Story(path: "Variants", { Card() }, cardView)
                .variant("mixed") { _ in }
                .variant("Mixed") { _ in })
            .story(Story(path: "Plain", { Card() }, cardView))
        try host.openAt(story: "Variants", variant: "Mixed")
        #expect(host.currentVariant?.name == "Mixed")
        #expect(throws: PlaygroundLookupError.unknownVariant(name: "1", story: "Plain", available: [])) {
            try host.openAt(story: "Plain", variant: "1")
        }
        #expect(host.selectedStoryPath == "Variants")
        #expect(host.currentVariant?.name == "Mixed")
        let rt = runtime(host)
        try rt.openPlayground(at: "Variants", variant: "Mixed")
        #expect(rt.playgroundLive?.variantIndex() == 1)
        #expect(throws: PlaygroundLookupError.unknownVariant(name: "1", story: "Plain", available: [])) {
            try rt.openPlayground(at: "Plain", variant: "1")
        }
        #expect(rt.playgroundLive?.variantIndex() == 1)
    }

    @Test func matchingAndSlugRulesKeepNonASCIIKeysAndExactNamesDistinct() throws {
        #expect(Playground<Int>.slug("  Déjà Vu///音声 42_") == "déjà-vu-音声-42")
        #expect(Playground<Int>.slug("Timeline/Send") == "timeline-send")
        #expect(playgroundLetter("É") == "É" && playgroundLetter("A") == "a")
        let pg = Playground<Int>().enabled(true)
            .story(Story(path: "Cards/Title", { Card() }, cardView))
            .story(Story(path: "Tags/title", { Card() }, cardView)
                .variant("A") { _ in }
                .trigger("É", "Capital") { card, _ in card.count = 1 })
        let rt = runtime(pg)
        let live = try #require(rt.playgroundLive)
        try rt.openPlayground(at: "title")
        #expect(live.path(of: live.selected) == "Tags/title")
        #expect(live.variantKey("1") == .variant(0))
        #expect(live.variantKey("1️⃣") == nil)
        #expect(live.triggerRequest(for: "é") == nil)
        try rt.playgroundTrigger("É")
        #expect(rt.playgroundState(as: Card.self)?.count == 1)
    }
}
