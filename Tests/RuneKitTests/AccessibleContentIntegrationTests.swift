import Foundation
import Testing
@testable import Rune
import RuneKit

/// Reader output and interaction are checked on the mounted controls, including
/// the browser projection. Stable keys scope repeated slot names to their card.
@MainActor
struct AccessibleContentIntegrationTests {
    private typealias Object = [String: Any]
    private func all(_ root: AccessibilityNode) -> [AccessibilityNode] {
        [root] + root.children.flatMap { all($0) }
    }

    private func browser<S>(_ rt: Runtime<S>) throws -> [Object] {
        let data = try #require(WebAccessibilityProjection().update(rt))
        let packet = try #require(JSONSerialization.jsonObject(with: data) as? Object)
        func visit(_ object: Object) -> [Object] {
            if let root = object["root"] as? Object { return visit(root) }
            let nodes = (object["children"] ?? object["nodes"]) as? [Object] ?? []
            return [object] + nodes.flatMap { visit($0) }
        }
        return visit(packet)
    }

    private func tick<S>(_ rt: Runtime<S>, from time: Double) {
        _ = rt.frame(at: time)
        rt.settleAll()
        _ = rt.frame(at: time + 1 / 60)
    }

    @Test func standaloneLinksExposeOneTargetAndRespectExplicitActions() throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: 0, viewport: Vec2(500, 260)) { _, _ in
            let link = Link<Int>("See all").help("Show every item")
                .trailingIcon(KitIcons.arrowRight).onPress { $0 += 1 }
            let destination = Link<Int>("Docs").leadingIcon(kit.glyph.search).href("https://example.com/docs")
            let replaced = Link<Int>("Override").href("https://example.com/ignored").onPress { $0 += 10 }
            let disabled = Link<Int>("Unavailable").href("https://example.com/disabled")
                .onPress { $0 += 100 }.disabled()
            return col().sizeFull().itemsStart().gap(8)
                .child(link.build(kit).key("all"))
                .child(destination.build(kit).key("docs"))
                .child(replaced.build(kit).key("override"))
                .child(disabled.build(kit).key("off"))
        }
        rt.setFullKeyboardAccess(true)
        tick(rt, from: 0)
        let nodes = all(rt.accessibilitySnapshot())
        let link = try #require(nodes.first { $0.id == "all" })
        #expect(link.role == .link && link.label == "See all")
        #expect(link.isFocusable && link.children.isEmpty)
        #expect(!nodes.contains { $0.role == .image })
        let mirror = try browser(rt)
        let accessible = try #require(mirror.first { $0["key"] as? String == "all" })
        #expect(accessible["description"] as? String == "Show every item")
        let destination = try #require(mirror.first { $0["key"] as? String == "docs" })
        #expect(destination["role"] as? String == "link")
        #expect(destination["url"] as? String == "https://example.com/docs")
        #expect(rt.accessibilityAction("all", .press, at: 0.1))
        #expect(rt.accessibilityAction("all", .focus, at: 0.2))
        #expect(rt.focusedKey == "all")
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0.3)
        _ = rt.keyDown(KeyEvent(key: .text(" ")), at: 0.4)
        _ = rt.keyUp(KeyEvent(key: .text(" ")), at: 0.45)
        tick(rt, from: 0.5)
        #expect(rt.state == 3)
        #expect(rt.accessibilityAction("docs", .press, at: 0.6))
        #expect(rt.takeUrlRequests().map(\.url) == ["https://example.com/docs"])
        #expect(rt.accessibilityAction("override", .press, at: 0.7))
        #expect(!rt.accessibilityAction("off", .press, at: 0.8))
        #expect(rt.takeUrlRequests().isEmpty)
        #expect(rt.state == 13)
    }

    @Test(arguments: [false, true])
    func linksMirrorSlotsAndUnderlineOnlyDuringHoverOrKeyboardFocus(_ rtl: Bool) throws {
        let kit = Kit.neutral(dark: false)
        let rt = Runtime(state: 0, viewport: Vec2(420, 160)) { _, _ in
            let link = Link<Int>("More").leadingIcon(kit.glyph.search).trailingIcon(KitIcons.arrowRight)
                .onPress { $0 += 1 }.build(kit).key("more")
            return col().sizeFull().itemsStart().dir(rtl ? .rtl : .ltr).child(link)
        }
        rt.setFullKeyboardAccess(true)
        tick(rt, from: 0)
        let before = try #require(rt.element(byKey: "leading"))
        let title = try #require(rt.element(byKey: "label"))
        let after = try #require(rt.element(byKey: "trailing"))
        let dir: Float = rtl ? -1 : 1
        #expect((title.rect[0] - before.rect[0]) * dir > 0)
        #expect((after.rect[0] - title.rect[0]) * dir > 0)
        #expect(title.textColor == kit.c.textAccent)
        let underline = try #require(rt.element(byKey: "underline"))
        #expect(underline.opacity < 0.05)
        rt.pointerMove(to: try rt.findClickPoint("more"), at: 0.1)
        tick(rt, from: 0.2)
        #expect(rt.currentCursor() == .pointer)
        #expect(try #require(rt.element(byKey: "underline")).opacity > 0.95)
        rt.pointerLeave(at: 0.3)
        tick(rt, from: 0.4)
        #expect(try #require(rt.element(byKey: "underline")).opacity < 0.05)
        rt.update(at: 0.5) { _, tx in tx.focus("more", ring: true) }
        tick(rt, from: 0.6)
        #expect(try #require(rt.element(byKey: "underline")).opacity > 0.95)
    }

    @Test(arguments: [false, true])
    func calloutDecorationsStayHiddenAndCloseRemainsActionable(_ rtl: Bool) throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: 0, viewport: Vec2(500, 430)) { _, _ in
            let warning = Callout<Int>.warning().title("Unsaved changes").description("Save before closing.")
                .action(Button<Int>("Save").build(kit).key("save")).onClose { $0 += 1 }
            return col().sizeFull().gap(8).dir(rtl ? .rtl : .ltr)
                .child(warning.build(kit).key("warning"))
                .child(Callout<Int>.danger().title("Save failed").role(.alert).build(kit).key("failure"))
                .child(Callout<Int>.success().title("Saved").role(.status).build(kit).key("saved"))
        }
        tick(rt, from: 0)
        let nodes = all(rt.accessibilitySnapshot())
        let warning = try #require(nodes.first { $0.id == "warning" })
        #expect(warning.role == .note && warning.label == "Unsaved changes")
        let children = all(warning)
        #expect(!children.contains { $0.id == "icon" || $0.role == .image })
        #expect(children.contains { $0.id == "description" && $0.label == "Save before closing." })
        #expect(children.contains { $0.role == .button && $0.label == "Save" })
        #expect(children.contains { $0.role == .button && $0.id == "close" && $0.label == "Close" })
        #expect(nodes.first { $0.id == "failure" }?.liveRegion == .assertive)
        #expect(nodes.first { $0.id == "saved" }?.liveRegion == .polite)
        let icon = try #require(rt.elements().first { $0.path.hasSuffix("/@warning/@icon") })
        let close = try #require(rt.element(byKey: "close"))
        #expect(rtl ? icon.rect[0] > close.rect[0] : icon.rect[0] < close.rect[0])
        #expect(rt.accessibilityAction("close", .press, at: 0.1))
        #expect(rt.state == 1)
    }

    @Test func headingsPreserveAllSixLevelsInBothTreesAndReuseSmallTypography() throws {
        let kit = Kit.neutral(dark: true)
        let labels = ["One", "Two", "Three", "Four", "Five", "Six"]
        let document = labels.enumerated().map {
            String(repeating: "#", count: $0.offset + 1) + " " + $0.element
        }.joined(separator: "\n\n")
        let levels = MarkdownParser.parseAST(document).compactMap { block -> Int? in
            guard case .heading(let level, _) = block else { return nil }
            return level
        }
        #expect(levels == Array(1...6))
        let rt = Runtime(state: document, viewport: Vec2(640, 700)) { source, _ in
            col().w(600).child(Markdown(source).render(.fromKit(kit)).key("doc"))
        }
        tick(rt, from: 0)
        let native = all(rt.accessibilitySnapshot()).filter { $0.role == .heading }
        #expect(native.compactMap(\.label) == labels)
        #expect(native.compactMap(\.level) == Array(0...5))
        let mirror = try browser(rt).filter { $0["role"] as? String == "heading" }
        #expect(mirror.compactMap { $0["name"] as? String } == labels)
        #expect(mirror.compactMap { $0["level"] as? Int } == Array(1...6))
        let headings = rt.elements().filter { $0.role == .heading }
        try #require(headings.count == 6)
        for (index, heading) in headings.enumerated() {
            #expect(heading.level == index + 1)
            #expect(heading.textColor == (index < 3 ? kit.c.textBase : kit.c.textMuted))
        }
        for heading in headings.suffix(2) { #expect(abs(heading.rect[3] - headings[3].rect[3]) < 0.01) }
        let gap45 = headings[4].rect[1] - headings[3].rect[1] - headings[3].rect[3]
        let gap56 = headings[5].rect[1] - headings[4].rect[1] - headings[4].rect[3]
        #expect(abs(gap45 - gap56) < 0.01)
    }

    @Test func toastOverridesReachBothReadersAndLeaveChildActionsExposed() throws {
        let kit = Kit.neutral(dark: false)
        func mount(_ role: String, quiet: Bool) -> Runtime<Int> {
            let rt = Runtime(state: 0, viewport: Vec2(720, 480)) { _, _ in
                var card = Toast<Int>("failed", "Export failed").description("Disk full")
                    .child(Progress<Int>(value: 0.5).label("Export progress").build(kit, key: "progress"))
                    .child(Button<Int>("Copy details").onPress { $0 += 1 }.build(kit).key("copy"))
                    .closable().role(role)
                if quiet { card = card.liveRegion(.off) }
                return col().sizeFull().child(ToastRegion<Int>().toast(card.build(kit)).build())
            }
            tick(rt, from: 0)
            return rt
        }
        let alert = mount("alert", quiet: false)
        let node = try #require(all(alert.accessibilitySnapshot()).first { $0.id == "failed" })
        #expect(node.role == .alert && node.label == "Export failed")
        #expect(node.liveRegion == .assertive)
        #expect(all(node).contains { $0.id == "progress" && $0.role == .progress })
        #expect(all(node).contains { $0.id == "copy" && $0.label == "Copy details" })
        let mirror = try browser(alert)
        #expect(mirror.first { $0["key"] as? String == "failed" }?["role"] as? String == "alert")
        #expect(mirror.first { $0["key"] as? String == "copy" }?["name"] as? String == "Copy details")
        #expect(alert.accessibilityAction("copy", .press, at: 0.1))
        #expect(alert.state == 1)
        let quiet = mount("alert", quiet: true)
        let muted = try #require(all(quiet.accessibilitySnapshot()).first { $0.id == "failed" })
        #expect(muted.role == .alert && muted.liveRegion == nil)
        let fallback = mount("   ", quiet: false)
        let status = try #require(all(fallback.accessibilitySnapshot()).first { $0.id == "failed" })
        #expect(status.role == .status && status.liveRegion == .polite)
    }
}
