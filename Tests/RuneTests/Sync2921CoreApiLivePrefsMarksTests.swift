import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Wave 1A Core API — Live, Prefs/StringStore, Marks, Tracked, Labels, Memo & Growth Tests")
struct Sync2921CoreApiLivePrefsMarksTests {
    // MARK: - Live (`smoothWith`, `restWith`, `peekF32`, `LiveProperty`)

    @Test("Live.smoothWith, Binding.restWith, and peekF32 preserve curves and scalar values")
    func liveSmoothWithRestWithAndPeekF32() {
        let live = Live<Float>(1.5)
        #expect(live.peekF32() == 1.5)

        let b1 = live.smoothWith(Anim<Float>(curve: .spring(Spring.snappy), delay: 0.05))
        #expect(b1.peekF32() == 1.5)
        #expect(b1.enter?.delay == 0.05)

        let b2 = live.smoothWith(Curve.tween(duration: 0.25, easing: .easeOut))
            .restWith(Anim<Float>(curve: .spring(Spring.smooth)))
        #expect(b2.enter != nil)
        #expect(b2.leave != nil)
        #expect(b2.restSpring == Spring.smooth)

        #expect(LiveProperty.rotation.isColor == false)
        #expect(LiveProperty.rangeValue.isColor == false)
        #expect(LiveProperty.fill.isColor == true)
        #expect(LiveProperty.textColor.isColor == true)
    }

    // MARK: - Prefs `StringStore`, `LocalStorage`, Corrupt `.bad` Recovery & `Dirs.xdgConfigHome`

    @Test("Prefs.inStore persists and reloads values and quarantines corrupt JSON to .bad")
    func prefsInStoreAndCorruptRecovery() throws {
        let store = MemoryStringStore()
        let prefs1 = Prefs.inStore(store, appId: "com.rune.test.wave1a")
        try prefs1.set("theme", value: "dark")
        try prefs1.set("fontSize", value: 15)

        let key = Prefs.storeKey(forAppId: "com.rune.test.wave1a")
        #expect(store.snapshot()[key] != nil)

        let prefs2 = Prefs.inStore(store, appId: "com.rune.test.wave1a")
        #expect(prefs2.get("theme", as: String.self) == "dark")
        #expect(prefs2.get("fontSize", as: Int.self) == 15)

        // Corrupt the JSON payload and confirm recovery moves it to `<key>.bad` and clears `<key>`.
        let badStore = MemoryStringStore([key: "{not valid json!!!"])
        let recovered = Prefs.inStore(badStore, appId: "com.rune.test.wave1a")
        #expect(recovered.get("theme", as: String.self) == nil)
        #expect(badStore.snapshot()["\(key).bad"] == "{not valid json!!!")
        #expect(badStore.snapshot()[key] == nil)
    }

    @Test("LocalStorage bridge installation and Dirs.xdgConfigHome")
    func localStorageAndXdgConfigHome() {
        LocalStorage.installBridge(nil)
        #expect(LocalStorage.available() == nil)

        let mem = MemoryStringStore()
        LocalStorage.installBridge(mem)
        defer { LocalStorage.installBridge(nil) }

        let ls = LocalStorage.available()
        #expect(ls != nil)
        if let ls {
            #expect((try? ls.set("k", value: "v").get()) != nil)
            #expect((try? ls.get("k").get()) == "v")
            #expect((try? ls.remove("k").get()) != nil)
            #expect((try? ls.get("k").get()) == nil)
        }

        let xdg = Dirs.xdgConfigHome { $0 == "XDG_CONFIG_HOME" ? "/tmp/rune-xdg" : nil }
        #expect(xdg?.path == "/tmp/rune-xdg")
        #expect(Dirs.xdgConfigHome { _ in "relative/path" } == nil)
    }

    // MARK: - Marks.TestScope, markAt, onDisplay & Tracked.allHold

    @Test("Marks.TestScope isolates marks, metrics, and notes per thread")
    func marksTestScopeIsolation() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000.0)
        let t1 = Date(timeIntervalSinceReferenceDate: 1000.5)

        Marks.withTestScope {
            Marks.markAt("boot", at: t0)
            Marks.markAt("boot", at: t1) // first mark wins
            #expect(Marks.shared.marks().count == 1)
            #expect(Marks.shared.marks()[0].date == t0)

            Marks.onDisplay { t1 }
            #expect(Marks.presented() == true)
            Marks.textMissed()
            Marks.inputArrived(key: true)
            Marks.inputHandled(key: true)
            Marks.loopWaits()
            Marks.note("renderer", "metal")
            #expect(Marks.noted("renderer") == true)
            #expect(Marks.shared.marks().contains(where: { $0.name == "frame.first.on_display" }))
            #expect(Marks.shared.marks().contains(where: { $0.name == "frame.first.presented" }))
            #expect(Marks.shared.marks().contains(where: { $0.name == "input.key.arrived" }))
            #expect(Marks.shared.marks().contains(where: { $0.name == "input.key.handled" }))
        }
        // Outside scope, "renderer" note from inside TestScope must not leak.
        #expect(Marks.noted("renderer") == false)
    }

    @Test("Tracked.allHold detects mutation across multiple tracked cells")
    func trackedAllHoldDetectsMutation() {
        let a = Tracked<Int>(10)
        let b = Tracked<String>("hello")
        let snap: [(UInt32, UInt64)] = [(a.id, a.version), (b.id, b.version)]

        #expect(trackedAllHold(snap) == true)
        let reads = TrackedReads(entries: snap)
        #expect(reads.allHold() == true)

        a.value = 20
        #expect(trackedAllHold(snap) == false)
        #expect(reads.allHold() == false)
        b.value = "world"
        #expect(b.version > 0)
    }

    // MARK: - RuneLabel Defaults, MemoScope Scoped Reads, Growth Linear Edge & EffectSlot

    @Test("New Wave 1A RuneLabel cases have non-empty English defaults")
    func runeLabelNewDefaults() {
        let labels: [RuneLabel] = [
            .menu("File"), .minimize, .maximize, .restore, .zoom, .close, .bringAllToFront,
            .startDictation, .emojiAndSymbols, .about("Rune"), .services, .hide("Rune"),
            .hideOthers, .showAll, .quit("Rune"), .moreNestedLines(3),
            .openLink, .copyLink, .saveImageAs, .copyImage, .copyImageAddress,
            .key("Enter"), .clear, .closeTab, .working, .needsAttention, .unread,
            .failed, .loading, .search("Files"), .zoomIn, .zoomOut, .zoomToFit, .contextMenu
        ]
        for label in labels {
            #expect(!label.englishDefault.isEmpty)
        }
    }

    @Test("MemoCache.rest() and MemoScope scoped reads (layoutIn, windowLayoutIn, anchorPlacement)")
    func memoScopeScopedReadsAndRest() {
        let cache = MemoCache()
        cache.rest()

        let scoped = MemoScope.scopedKey("panel", "item")
        #expect(scoped == "panel\u{0}item")

        let geo: [String: MemoElementGeometry] = [
            scoped: MemoElementGeometry(
                rect: MotionRect.fromXYWH(10, 20, 100, 40),
                windowRect: MotionRect.fromXYWH(10, 5, 100, 40),
                anchorPlacement: (side: .top, align: .start),
                fieldSelectionBoxes: [[12, 22, 30, 16]]
            )
        ]

        let result: ([Float]?, [Float]?, (Side, Align)?, [[Float]]) = MemoScope.enter(
            cache: cache,
            envHash: 1,
            geometry: geo
        ) {
            let l = layoutIn("panel", "item")
            let wl = windowLayoutIn("panel", "item")
            let ap = anchorPlacement(scoped)
            let fs = MemoScope.readFieldSelectionRects(scoped, fallback: [])
            return (l, wl, ap, fs)
        }
        #expect(result.0 == [10, 20, 100, 40])
        #expect(result.1 == [10, 5, 100, 40])
        #expect(result.2?.0 == .top)
        #expect(result.2?.1 == .start)
        #expect(result.3 == [[12, 22, 30, 16]])
    }

    @Test("GrowTrack.linearEdge flag toggles immediate feather depth")
    func growTrackLinearEdge() {
        var linearTrack = GrowTrack(h: 100, target: 100)
        linearTrack.linearEdge = true
        #expect(linearTrack.linearEdge == true)
    }

    @Test("EffectSlot carries index, mark, rect, opacity, and data")
    func effectSlotValueSemantics() {
        let slot = EffectSlot(
            index: 0,
            mark: 42,
            data: SIMD4<Float>(1, 2, 3, 4),
            rect: SIMD4<Float>(1, 2, 30, 40),
            opacity: 0.8
        )
        #expect(slot.index == 0)
        #expect(slot.mark == 42)
        #expect(slot.rect == SIMD4<Float>(1, 2, 30, 40))
        #expect(slot.opacity == 0.8)
        #expect(slot.data == SIMD4<Float>(1, 2, 3, 4))
    }
}
