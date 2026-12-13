import Testing
import RuneMotion
@testable import Rune

@Suite("Accessibility frame invalidation")
@MainActor
struct AccessibilityFrameStampTests {
    /// Compare the incremental publisher with an uncached projection on the same
    /// layout without invalidating the publisher's own retained branch records.
    private func compare<S>(_ rt: Runtime<S>, link: AccessibilityLink, against fresh: AccessibilityTreeState,
                            title: String = "Reader") -> AccessibilityTreeUpdate? {
        let actual = link.service(runtime: rt, windowTitle: title, now: 1)
        let saved = rt.accessibilityProjectionCache
        rt.accessibilityProjectionCache = nil
        let root = rt.nativeAccessibilitySnapshot()
        rt.accessibilityProjectionCache = saved
        let expected = fresh.diff(root: root, windowTitle: title, announcement: rt.a11yAnnouncement, now: 1)
        #expect(actual == expected)
        return actual
    }

    @Test func reshapedSelectableTextDropsAndRestoresRunsWithoutACommit() throws {
        let rt = Runtime(state: (), viewport: Vec2(330, 70)) { _, _ in
            text("abcdefgh").key("selectable").sizeFull().selectable()
        }
        _ = rt.frame(at: 0)
        let node = try #require(rt.flatNodes.first { $0.key == "selectable" })
        let box = try #require(rt.nodeTextLayouts[node.nodeId]?.box)
        let original = box.shaped
        defer { box.shaped = original }
        let fresh = AccessibilityTreeState(), link = AccessibilityLink()
        link.activate()
        _ = try #require(compare(rt, link: link, against: fresh))
        let runs = rt.nativeAccessibilitySnapshot().children.filter { $0.roleNameOverride == "text-run" }
        #expect(!runs.isEmpty)
        let commit = rt.commitCount
        for marker in ["", "...", "⋯⋯"] {
            box.shaped.elided = TextElision(head: 1, tail: 6, ellipsis: marker)
            _ = try #require(compare(rt, link: link, against: fresh))
            #expect(!rt.nativeAccessibilitySnapshot().children.contains { $0.roleNameOverride == "text-run" })
            box.shaped = original
            _ = try #require(compare(rt, link: link, against: fresh))
            #expect(rt.nativeAccessibilitySnapshot().children.filter { $0.roleNameOverride == "text-run" } == runs)
            #expect(compare(rt, link: link, against: fresh) == nil)
        }
        #expect(rt.commitCount == commit)
    }

    @Test func movingBetweenLeafControlsPublishesOnlyTheChangedFocus() throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 600)) { _, _ in
            col().key("root").sizeFull().children((0..<20).map { i in
                row().key("btn-\(i)").role(.button).label("Button \(i)").focusable().size(200, 20)
            })
        }
        rt.frame(at: 0)
        let fresh = AccessibilityTreeState(), link = AccessibilityLink()
        link.activate()
        _ = try #require(compare(rt, link: link, against: fresh))
        let cache = try #require(rt.accessibilityProjectionCache)
        let before = cache.completedRead
        for (key, changed) in [("btn-7", ["btn-7"]), ("btn-2", ["btn-2", "btn-7"]), ("", ["btn-2"])] {
            rt.focusedPath = rt.flatNodes.first { $0.key == key }?.path
            let moved = try #require(compare(rt, link: link, against: fresh))
            #expect(moved.updatedNodes.map(\.id) == changed)
            #expect(moved.updatedNodes.filter(\.isFocused).map(\.id) == (key.isEmpty ? [] : [key]))
            #expect(moved.changes == AccessibilityChanges())
            #expect(cache.completedRead == before)
        }
        #expect(compare(rt, link: link, against: fresh) == nil)
    }

    @Test func stableFramesSkipProjectionAndFollowOnlyOutermostClips() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(500, 400)) { step, _ in
            var root: El<Int> = col().key("root").size(500, 400)
            for index in 0..<48 {
                root = root.child(el().key("item\(index)").role(.button).label("Static").size(20, 3))
            }
            let island: El<Int> = el().key("outer").size(150, 60).a11yClip().children([
                el().key("inner").size(80, 40).a11yClip()
                    .child(el().key("inside").role(.button).label("Inside").size(40, 20)),
                el().key("after-inner").role(.button).label("Neighbor").size(20, 10)
            ])
            if step != 2 { root = root.child(island) }
            root = root.child(el().key("between").role(.button).label("Before").size(20, 15))
            if step == 0 {
                root = root.child(el().key("sibling").size(90, 30).a11yClip()
                    .child(el().key("inside2").role(.button).label("Sibling").size(30, 12)))
            }
            return root
        }
        rt.frame(at: 0)
        let fresh = AccessibilityTreeState(), link = AccessibilityLink()
        link.activate()
        let initial = try #require(compare(rt, link: link, against: fresh))
        #expect(initial.isFullTree)
        let cache = try #require(rt.accessibilityProjectionCache)
        let index = cache.frameIndex
        #expect(index.scanned == rt.flatNodes.count)
        #expect(index.clips.map(\.count) == [4, 2])
        let previous = cache.completedRead
        for _ in 0..<8 {
            #expect(link.service(runtime: rt, windowTitle: "Reader") == nil)
            #expect(cache.completedRead == previous)
            #expect(index.scanned == 0)
            #expect(index.scannedClips == 6)
        }

        let path = try #require(rt.flatNodes.first { $0.key == "inside" }?.path)
        rt.presentedRectByPath[path] = .fromXYWH(400, 350, 40, 20)
        let clipped = try #require(compare(rt, link: link, against: fresh))
        #expect(clipped.updatedNodes.contains { $0.id == "inside" && $0.bounds == nil })
        let ordinary = try #require(rt.flatNodes.first { $0.key == "between" }?.path)
        rt.presentedRectByPath[ordinary] = .fromXYWH(80, 90, 20, 15)
        let moved = try #require(compare(rt, link: link, against: fresh))
        #expect(moved.changes.moved)
        #expect(moved.updatedNodes.contains { $0.id == "between" })
        for step in [1, 2] {
            let time = Double(step)
            rt.update(at: time) { state, _ in state = step }
            rt.frame(at: time)
            _ = compare(rt, link: link, against: fresh)
            _ = compare(rt, link: link, against: fresh)
            #expect(rt.accessibilityProjectionCache?.frameIndex.clips.map(\.count) == (step == 1 ? [4] : []))
            #expect(rt.accessibilityProjectionCache?.frameIndex.scannedClips == (step == 1 ? 4 : 0))
        }
    }

    @Test func clockDrivenRangesPublishTheirFinalValueWithoutAnotherCommit() throws {
        let meter = Tween<Float>.linear(from: 12, to: 36, duration: 1)
        let rt = Runtime(state: 0, viewport: Vec2(200, 80)) { _, _ in
            el().key("meter").role(.progress).label("Download")
                .rangeValue(12.0, min: 0, max: 100).liveRangeValue(meter).size(100, 18)
        }
        rt.frame(at: 0)
        let commit = rt.commitCount
        let link = AccessibilityLink(), fresh = AccessibilityTreeState()
        link.activate()
        for time in [0.0, 0.25, 0.5, 0.75, 1.0] {
            if time > 0 { rt.frame(at: time) }
            let update = try #require(compare(rt, link: link, against: fresh))
            #expect(update.updatedNodes.contains { $0.id == "meter" && $0.range?.value == 12 + time * 24 })
            #expect(compare(rt, link: link, against: fresh) == nil)
        }
        rt.frame(at: 1.5)
        #expect(compare(rt, link: link, against: fresh) == nil)
        #expect(rt.commitCount == commit)
    }

    @Test func liveValuesAnnouncementsAndForcedPublicationBypassTheIdlePath() throws {
        let value = Live<Float>(0.1)
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 80)) { _, _ in
            el().key("meter").role(.progress).label("Download")
                .rangeValue(0.1, min: 0, max: 1).liveRangeValue(value).size(100, 18)
        }
        rt.frame(at: 0)
        let commit = rt.commitCount
        let link = AccessibilityLink(), fresh = AccessibilityTreeState()
        link.activate()
        _ = compare(rt, link: link, against: fresh)
        #expect(compare(rt, link: link, against: fresh) == nil)
        value.set(0.75)
        let progress = try #require(compare(rt, link: link, against: fresh))
        #expect(progress.updatedNodes.contains { $0.id == "meter" && $0.range?.value == 0.75 })
        rt.a11yAnnouncement.say("Almost done", at: 0.5)
        let spoken = try #require(compare(rt, link: link, against: fresh))
        #expect(spoken.updatedNodes.contains { $0.id == AccessibilityTreeState.announcerID })
        let retitled = try #require(compare(rt, link: link, against: fresh, title: "Renamed"))
        #expect(retitled.windowTitle == "Renamed")
        rt.accessibilityActivity.session?.tree.forceFullUpdate()
        fresh.forceFullUpdate()
        let full = try #require(compare(rt, link: link, against: fresh, title: "Renamed"))
        #expect(full.isFullTree)
        #expect(compare(rt, link: link, against: fresh, title: "Renamed") != nil)
        #expect(compare(rt, link: link, against: fresh, title: "Renamed") == nil)
        #expect(rt.commitCount == commit)
    }
}
