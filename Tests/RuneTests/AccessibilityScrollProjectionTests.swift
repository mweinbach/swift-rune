import Testing
import RuneMotion
@testable import Rune

@Suite("Reader updates on scroll")
@MainActor
struct AccessibilityScrollProjectionTests {
    private func connect(_ rt: Runtime<Void>) throws -> (AccessibilityLink, AccessibilityTreeUpdate) {
        _ = rt.renderFrame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        let initial = try #require(link.service(runtime: rt, windowTitle: "Reader"))
        #expect(initial.isFullTree)
        return (link, initial)
    }

    private func scroll(_ rt: Runtime<Void>, _ link: AccessibilityLink, _ key: String, x: Float = 0, y: Float = 0)
        throws -> AccessibilityTreeUpdate {
        let before = rt.commitCount
        let now = rt.currentTime + 0.1
        _ = rt.updateIf(at: now) { _, tx in
            tx.scrollToInstant(key, x: x, y: y)
            return false
        }
        _ = rt.renderFrame(at: now)
        #expect(rt.commitCount == before, "scroll to (\(x), \(y)), commit mask \(rt.commitWhy)")
        let update = try #require(link.service(runtime: rt, windowTitle: "Reader"))
        #expect(!update.isFullTree)
        #expect(update.changes.moved)
        #expect(update.removedIDs.isEmpty)
        #expect(link.service(runtime: rt, windowTitle: "Reader") == nil)
        return update
    }

    @Test func aPinnedHeaderAndItsLinkMoveInContentCoordinates() throws {
        let rt = Runtime(state: (), viewport: Vec2(320, 200)) { _, _ in
            var section: El<Void> = col().key("section").wFull().shrink(0)
                .child(row().wFull().h(32).stickyTop(0)
                    .child(text("Section A").key("header").size(120, 32).selectable(true))
                    .child(text("See docs").key("link-host").size(140, 32)
                        .link(TextLink(4..<8, id: "docs")).onLink { _, _, _ in }))
            for i in 0..<20 {
                section = section.child(text("Row \(i)").key("row-\(i)").wFull().h(30))
            }
            return col().key("viewport").sizeFull().scrollY(stickBottom: false).child(section)
        }
        let (link, first) = try connect(rt)
        let initial = try #require(first.updatedNodes.first { $0.id == "header" })
        for y: Float in [150, 210, 0] {
            let update = try scroll(rt, link, "viewport", y: y)
            let ids = update.updatedNodes.map(\.id)
            #expect(ids.contains("viewport"))
            #expect(ids.contains("header"))
            #expect(ids.contains("docs"))
            #expect(!ids.contains { $0.hasPrefix("row-") })
            let work = try #require(rt.accessibilityProjectionCache?.stats)
            #expect(work.fingerprintsReused >= 20)
            let header = try #require(update.updatedNodes.first { $0.id == "header" })
            #expect(abs(header.frame.y - initial.frame.y) < 0.1)
        }
    }

    @Test func anchoredPopupIsIndependentOfItsScrollingAnchor() throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 200)) { _, _ in
            var list: El<Void> = col().wFull().shrink(0)
                .child(el().key("lead").role(.region).label("Lead").size(300, 100))
                .child(el().key("trigger").role(.button).label("Menu").size(80, 24).focusable())
            for i in 1..<15 {
                list = list.child(text("Item \(i)").key("item-\(i)").wFull().h(30))
            }
            return col().sizeFull()
                .child(col().key("viewport").size(300, 200).scrollY().child(list))
                .child(el().key("popup").role(.tooltip).label("Anchored").size(70, 20)
                    .anchored("trigger", side: .bottom, align: .start, gap: 0))
        }
        let (link, first) = try connect(rt)
        let before = try #require(first.updatedNodes.first { $0.id == "popup" })
        let update = try scroll(rt, link, "viewport", y: 60)
        let ids = update.updatedNodes.map(\.id)
        #expect(ids.contains("viewport"))
        #expect(!ids.contains("trigger"))
        #expect(!ids.contains { $0.hasPrefix("item-") })
        let after = try #require(update.updatedNodes.first { $0.id == "popup" })
        #expect(abs((before.frame.y - after.frame.y) - 60) < 0.1)
    }

    @Test func stickyLeftAndNestedScrollersUseTheRightAxes() throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 200)) { _, _ in
            col().sizeFull()
                .child(col().key("outer").size(300, 200).scrollXY()
                    .child(col().key("content").minW(1_000).shrink(0)
                        .child(row().size(300, 30).stickyLeft(0)
                            .child(el().key("action").role(.button).label("Action").size(40, 20).focusable()))
                        .child(col().key("inner").size(260, 80).scrollY()
                            .child(el().key("body").size(260, 300).shrink(0).role(.region).label("Body")))
                        .child(el().size(300, 500))))
        }
        let (link, _) = try connect(rt)
        let outer = try scroll(rt, link, "outer", x: 200, y: 16)
        let ids = outer.updatedNodes.map(\.id)
        #expect(ids.contains("outer"))
        #expect(ids.contains("action"))
        #expect(!ids.contains("body"))
        let inner = try scroll(rt, link, "inner", y: 75)
        #expect(inner.updatedNodes.map(\.id) == ["inner"])
    }
}
