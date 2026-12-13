import Testing
@testable import Rune
@testable import RuneKnobs
import RuneMotion

/// Gesture and overlay paths exercised through the production render frame.
@Suite("Floating knob controls")
@MainActor
struct KnobPanelGestureTests {
    private struct Model {
        var knobs = Knobs()
        var host = TextEdit()
    }

    @MainActor
    private final class Probe {
        let groups: [KnobGroup]
        let runtime: Runtime<Model>
        var time: Double = 0

        init(rtl: Bool = false, inline: Bool = false) {
            let groups = [
                KnobGroup("Left", region: "left", knobs: [
                    .float("Left size", min: 0, max: 10, default: 5),
                    .choice("Surface", labels: ["Flat", "Soft", "Tonal", "Hairline", "Minimal", "Card"], default: 1)
                ]),
                KnobGroup("Inner", region: "inner", knobs: [.float("Inner gap", min: 0, max: 1, default: 0.5)]),
                KnobGroup("Right", region: "right", knobs: [.float("Right pad", min: 0, max: 40, default: 20)])
            ]
            var state = Model()
            state.knobs.show()
            self.groups = groups
            self.runtime = Runtime(state: state, viewport: Vec2(1000, 700), pixelScale: 1) { model, _ in
                let host: El<Model> = col().key("host").wFull().hFull().dir(rtl ? .rtl : .ltr)
                if inline {
                    return host.child(col().w(300).child(
                        RuneKnobs.inline(knobs: model.knobs, groups: groups, keyPath: \Model.knobs)))
                }
                return host
                    .child(textInput(key: "host-input", \Model.host).size(160, 32))
                    .child(row().wFull().grow(1)
                        .child(col().key("left").w(400).hFull()
                            .child(el().key("inner").size(200, 200)))
                        .child(col().key("right").grow(1).hFull()))
                    .child(RuneKnobs.layer(knobs: model.knobs, groups: groups, keyPath: \Model.knobs))
            }
            settle()
        }

        func settle(_ count: Int = 3) {
            for _ in 0..<count {
                time += 1.0 / 60.0
                _ = runtime.renderFrame(at: time)
            }
        }

        func rect(_ key: String) throws -> [Float] {
            let info = try #require(runtime.element(byKey: key), "missing \(key)")
            return info.rect
        }

        func point(_ key: String, fraction: Float = 0.5) throws -> Vec2 {
            let r = try rect(key)
            return Vec2(r[0] + r[2] * fraction, r[1] + r[3] * 0.5)
        }

        func move(_ point: Vec2) {
            time += 0.01
            runtime.pointerMove(to: point, at: time)
            settle(1)
        }

        func press(_ point: Vec2) {
            time += 0.01
            runtime.pointerDown(at: point, at: time)
            settle(1)
        }

        func release(_ point: Vec2) {
            time += 0.01
            runtime.pointerUp(at: point, at: time)
            settle()
        }

        func click(_ key: String, fraction: Float = 0.5) throws {
            let target = try point(key, fraction: fraction)
            move(target)
            press(target)
            release(target)
        }

        func key(_ value: Key) {
            time += 0.01
            _ = runtime.keyDown(KeyEvent(key: value), at: time)
            settle()
        }

        func drag(_ delta: Vec2) throws {
            let start = try point("knobs-header", fraction: 0.08)
            let end = Vec2(start.x + delta.x, start.y + delta.y)
            move(start)
            press(start)
            move(end)
            release(end)
        }
    }

    @Test func dockSlopLiveHitTargetsAndReopen() throws {
        let p = Probe(), panel = "knobs-floating-panel"
        let before = try p.rect(panel)
        #expect(abs(before[0] - 688) < 0.5 && abs(before[1] - 12) < 0.5)
        let start = try p.point("knobs-header", fraction: 0.08)
        p.move(start)
        #expect(p.runtime.currentCursor() == .grab)
        p.press(start)
        p.move(Vec2(start.x - 4, start.y))
        #expect(!p.runtime.state.knobs.isDraggingPanel)
        #expect(p.runtime.state.knobs.panelOffset == .zero)
        let still = try p.rect(panel)
        #expect(still == before)
        p.move(Vec2(start.x - 5, start.y))
        #expect(p.runtime.state.knobs.isDraggingPanel)
        #expect(p.runtime.currentCursor() == .grabbing)
        #expect(p.runtime.state.knobs.panelOffset == Vec2(-5, 0))
        let end = Vec2(start.x - 380, start.y + 240)
        p.move(end)
        p.release(end)
        #expect(!p.runtime.state.knobs.isDraggingPanel)
        #expect(p.runtime.currentCursor() == .grab)
        #expect(p.runtime.state.knobs.panelOffset == Vec2(-380, 240))
        let after = try p.rect(panel)
        #expect(abs(after[0] - 308) < 0.5 && abs(after[1] - 252) < 0.5)
        let slider = try p.rect("knobs-knob-0")
        let indexed = try #require(p.runtime.element(byKey: "knobs-knob-0"))
        let named = try #require(p.runtime.element(byKey: "knob-Left size"))
        #expect(indexed.path == named.path)
        #expect(indexed.rect == named.rect)
        #expect(slider[0] >= after[0] && slider[0] < before[0])
        try p.click("knobs-knob-0", fraction: 0.80)
        #expect(p.runtime.state.knobs.get(p.groups[0].knobs[0]) > 7.5)
        p.runtime.state.knobs.close()
        p.runtime.markNeedsCommit()
        p.settle()
        p.runtime.state.knobs.show()
        p.runtime.markNeedsCommit()
        p.settle()
        let reopened = try p.rect(panel)
        #expect(abs(reopened[0] - 308) < 0.5 && abs(reopened[1] - 252) < 0.5)
    }

    @Test func resizeCancelAndPhysicalDirection() throws {
        let p = Probe(rtl: true)
        let first = try p.rect("knobs-floating-panel")
        #expect(abs(first[0] - 688) < 0.5)
        try p.drag(Vec2(-320, 100))
        let stored = p.runtime.state.knobs.panelOffset
        #expect(stored == Vec2(-320, 100))
        p.runtime.setViewport(Vec2(440, 700))
        p.settle()
        let shrunk = try p.rect("knobs-floating-panel")
        #expect(abs(shrunk[0] - 12) < 0.5)
        try p.click("knobs-header", fraction: 0.08)
        #expect(p.runtime.state.knobs.panelOffset == stored)
        p.time += 1
        let from = try p.point("knobs-header", fraction: 0.08)
        p.move(from)
        p.press(from)
        p.move(Vec2(from.x + 25, from.y + 8))
        #expect(p.runtime.state.knobs.panelOffset == Vec2(-91, 108))
        p.runtime.cancelPointer(at: p.time + 0.01)
        p.settle()
        #expect(p.runtime.state.knobs.panelOffset == stored)
        p.runtime.setViewport(Vec2(1000, 700))
        p.settle()
        let restored = try p.rect("knobs-floating-panel")
        #expect(abs(restored[0] - 368) < 0.5)
    }

    @Test func heldDragReclampsThroughWindowResizes() throws {
        let p = Probe()
        let start = try p.point("knobs-header", fraction: 0.08)
        p.move(start)
        p.press(start)
        p.move(Vec2(start.x - 20, start.y - 10))
        p.move(Vec2(start.x - 520, start.y + 380))
        var end = start

        func checkBounds(_ width: Float) throws {
            let r = try p.rect("knobs-floating-panel")
            if width >= 324 {
                #expect(r[0] >= 11.5 && r[0] + r[2] <= width - 11.5)
            } else {
                #expect(abs(r[0] - max(0, (width - 300) / 2)) < 0.5)
            }
            #expect(r[1] >= 11.5 && r[1] + r[3] <= 328.5)
        }

        for width: Float in [460, 310, 220] {
            p.runtime.setViewport(Vec2(width, 340))
            p.settle()
            #expect(p.runtime.state.knobs.isDraggingPanel)
            try checkBounds(width)
            for delta in [Vec2(-400, 500), Vec2(400, -500), Vec2(0, 60)] {
                end = Vec2(start.x + delta.x, start.y + delta.y)
                p.move(end)
                try checkBounds(width)
            }
        }
        let before = try p.rect("knobs-floating-panel")
        p.release(end)
        #expect(!p.runtime.state.knobs.isDraggingPanel)
        try checkBounds(220)
        let after = try p.rect("knobs-floating-panel")
        #expect(abs(after[0] - before[0]) < 0.5 && abs(after[1] - before[1]) < 0.5)
    }

    @Test func doubleClickResetsDockAndHonorsReducedMotion() throws {
        for reduced in [true, false] {
            let p = Probe()
            p.runtime.setSystemReducedMotion(reduced)
            try p.drag(Vec2(-260, 180))
            let moved = try p.rect("knobs-floating-panel")
            let start = try p.point("knobs-header", fraction: 0.08)
            p.time += 1
            for _ in 0..<2 {
                p.press(start)
                p.move(Vec2(start.x + 1, start.y))
                p.release(Vec2(start.x + 1, start.y))
            }
            #expect(p.runtime.state.knobs.panelOffset == .zero)
            if !reduced {
                let middle = try p.rect("knobs-floating-panel")
                #expect(middle[0] > moved[0] + 1 && middle[0] < 687)
                #expect(middle[1] < moved[1] - 1 && middle[1] > 13)
                p.runtime.settleAll()
                p.settle()
            }
            let landed = try p.rect("knobs-floating-panel")
            #expect(abs(landed[0] - 688) < 0.5 && abs(landed[1] - 12) < 0.5)
        }
    }

    @Test func groupSteppersPreserveHostFocusAndInlineHasNoDragControl() throws {
        let p = Probe()
        try p.click("host-input")
        #expect(p.runtime.focusedKey == "host-input")
        try p.click("knobs-group-next")
        #expect(p.runtime.state.knobs.group == "Inner")
        #expect(p.runtime.focusedKey == "host-input")
        try p.click("knobs-group-prev")
        #expect(p.runtime.state.knobs.group == "Left")
        #expect(p.runtime.focusedKey == "host-input")
        let inline = Probe(inline: true)
        #expect(inline.runtime.element(byKey: "knobs-group") != nil)
        for key in ["knobs-group-prev", "knobs-group-next", "knobs-head-drag"] {
            #expect(inline.runtime.element(byKey: key) == nil)
        }
    }

    @Test func choiceAndSearchPopupsTrackMovedTriggerAndDismissOnPress() throws {
        let p = Probe()
        try p.drag(Vec2(-340, 74))
        let trigger = try p.rect("knobs-choice-0-1")
        try p.click("knobs-choice-0-1")
        #expect(p.runtime.state.knobs.choiceOpen(group: "Left", knob: "Surface"))
        let choices = try p.rect("knobs-choice-menu")
        #expect(abs((choices[0] + choices[2]) - (trigger[0] + trigger[2])) < 2)
        try p.click("knobs-opt-4")
        #expect(p.runtime.state.knobs.get(p.groups[0].knobs[1]) == 4)
        #expect(!p.runtime.state.knobs.menuOpen)
        let picker = try p.rect("knobs-group")
        try p.click("knobs-group")
        let search = try p.rect("knobs-group-menu")
        #expect(abs(search[0] - picker[0]) < 2)
        #expect(p.runtime.focusedKey == "knobs-group-input")
        p.key(.text("gap"))
        #expect(p.runtime.state.knobs.groupEdit.text == "gap")
        p.key(.enter)
        #expect(!p.runtime.state.knobs.menuOpen && p.runtime.state.knobs.group == "Inner")
        try p.click("knobs-group")
        #expect(p.runtime.state.knobs.groupsOpen)
        let outside = Vec2(24, 500)
        p.move(outside)
        p.press(outside)
        #expect(!p.runtime.state.knobs.menuOpen)
        p.release(outside)
    }
}
