import Rune
import RuneKit
import Testing

@MainActor
@Suite("Tab help follows the rendered label and incoming gap")
struct TabStripHelpTests {
    private static let title = "A long tab title that must be truncated by the current width"
    private static let sub = "Deeply nested folder/project/component/within/a/worktree/and/repository"
    private static let detail = "/repo/feature.swift"

    private struct Model {
        var enabled = true
        var drag = TabDragState()
        var dropped: [Int?] = []
        var log: [String] = []
    }

    private func bounds(_ rt: Runtime<Model>, _ key: String) throws -> [Float] {
        try #require(rt.presented(key)?.rect, "Missing \(key)")
    }

    @Test(arguments: [true, false])
    func wholePillFollowsTruncationAndExplicitHelp(lazy: Bool) throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: Model(), viewport: Vec2(1000, 90)) { state, _ in
            let items: [StripTabItem<Model>] = [
                .init(id: "p", title: "Pinned").pinned().helpDetail(Self.detail),
                .init(id: "short", title: "OK").helpDetail(Self.detail),
                .init(id: "long", title: Self.title).helpDetail(Self.detail),
                .init(id: "override", title: Self.title).helpDetail(Self.detail).help("Use this"),
                .init(id: "suppress", title: Self.title).helpDetail(Self.detail).help(""),
                .init(id: "wrapped", title: Self.title).help("Original").decorate { tab, _ in tab.help("Outer") },
                .init(id: "editing", title: Self.title).helpDetail(Self.detail).editor(el().size(52, 20))
            ]
            var strip = TabStrip<Model>(key: "s").overflow(.scroll()).tabMaxWidth(128)
                .helpWhenTruncated(state.enabled)
            if lazy {
                strip = strip.lazyTabs(items.map { TabSlot(id: $0.id, pinned: $0.isPinned) }) { items[$0] }
            } else {
                strip = strip.tabs(items)
            }
            return strip.build(state, kit: kit)
        }
        rt.nativeHelp = true
        _ = rt.frame(at: 0)
        rt.settleAll()
        _ = rt.frame(at: 0.1)
        func help(_ id: String) throws -> String? {
            let r = try bounds(rt, "s-tab-\(id)")
            return rt.helpRegions().first { region in
                abs(region.rect.x - r[0]) <= 0.1 && abs(region.rect.y - r[1]) <= 0.1
                    && abs(region.rect.z - r[0] - r[2]) <= 0.1 && abs(region.rect.w - r[1] - r[3]) <= 0.1
            }?.text
        }
        #expect(try help("p") == "Pinned\n\(Self.detail)")
        #expect(try help("short") == Self.detail)
        #expect(try help("long") == "\(Self.title)\n\(Self.detail)")
        #expect(try help("override") == "Use this")
        #expect(try help("suppress") == nil)
        #expect(try help("wrapped") == "Outer")
        #expect(try help("editing") == Self.detail)
        rt.update(at: 0.15) { model, _ in model.enabled = false }
        _ = rt.frame(at: 0.16)
        #expect(try help("p") == Self.detail)
        #expect(try help("long") == Self.detail)
        #expect(try help("override") == "Use this")
    }

    @Test func sidebarSubtitlesHaveSeparateHelp() throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: Model(), viewport: Vec2(180, 260)) { s, _ in
            TabStrip<Model>(key: "s", orientation: .vertical)
                .tabs([
                    .init(id: "short", title: "A").subtitle(Self.sub).helpDetail(Self.detail),
                    .init(id: "long", title: Self.title).subtitle(Self.sub),
                    .init(id: "full", title: Self.title).subtitle(Self.sub).help("Full override")
                ]).build(s, kit: kit)
        }
        rt.nativeHelp = true
        _ = rt.frame(at: 0)
        rt.settleAll()
        _ = rt.frame(at: 0.1)
        let regions = rt.helpRegions()
        #expect(regions.filter { $0.text == Self.sub }.count == 2)
        #expect(regions.contains { $0.text == Self.title })
        #expect(regions.contains { $0.text == Self.detail })
        #expect(regions.contains { $0.text == "Full override" })
        let first = try bounds(rt, "s-tab-short")
        #expect(regions.contains { $0.text == Self.sub && $0.rect.y >= first[1] && $0.rect.y < first[1] + first[3] })
    }

    @Test func incomingPayloadSlotSurvivesThroughDropAndThenClears() throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: Model(), viewport: Vec2(400, 140)) { state, _ in
            let strip = TabStrip<Model>(key: "s").tabs([
                .init(id: "a", title: "Alpha"), .init(id: "b", title: "Beta"), .init(id: "c", title: "Gamma")
            ]).dragState(\.drag, current: state.drag).viewportWidth(360).build(state, kit: kit)
                .onPayloadHover { state, event, _ in
                    if event.left() {
                        state.drag.setIncoming(point: nil)
                        state.log.append("leave")
                    } else if let point = event.point() {
                        state.drag.setIncoming(point: Vec2(point.windowX, point.windowY))
                        state.log.append(event.entered() ? "enter" : "over")
                    }
                }
                .onPayloadDropAs(Int.self) { state, _, _, _ in
                    state.dropped.append(state.drag.incomingSlot())
                    state.log.append("drop")
                }
            return col().size(400, 140)
                .child(el().key("source").size(80, 40).dragPayload(9))
                .child(strip)
        }
        _ = rt.frame(at: 0)
        rt.settleAll()
        _ = rt.frame(at: 0.015)
        let b = try bounds(rt, "s-tab-b")
        let p = Vec2(b[0] + b[2] * 0.75, b[1] + b[3] * 0.5)
        rt.pointerDown(at: Vec2(20, 20), at: 0.02)
        rt.pointerMove(to: p, at: 0.03)
        _ = rt.frame(at: 0.04)
        let slot = try #require(rt.state.drag.incomingSlot())
        #expect(slot == 2)
        rt.pointerUp(at: p, at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.dropped == [slot])
        #expect(rt.state.drag.incomingSlot() == nil)
        #expect(rt.state.log == ["enter", "drop", "leave"])
        rt.update(at: 0.08) { state, _ in state.log.removeAll() }
        rt.pointerDown(at: Vec2(20, 20), at: 0.10)
        rt.pointerMove(to: p, at: 0.12)
        _ = rt.frame(at: 0.14)
        #expect(rt.state.drag.incomingSlot() != nil)
        rt.pointerUp(at: Vec2(500, 500), at: 0.16)
        _ = rt.frame(at: 0.18)
        #expect(rt.state.dropped.count == 1)
        #expect(rt.state.drag.incomingSlot() == nil)
        #expect(rt.state.log == ["enter", "leave"])
    }
}
