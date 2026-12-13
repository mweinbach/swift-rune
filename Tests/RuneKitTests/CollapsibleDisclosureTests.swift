import Rune
import RuneKit
import RuneMotion
import Testing

@MainActor
@Suite("Collapsible disclosure tokens and accessible labels")
struct CollapsibleDisclosureTests {
    private func mount(_ rtl: Bool = false, reduced: Bool = false, spring: Spring? = nil) -> Runtime<Bool> {
        let runtime = Runtime(state: false, viewport: Vec2(320, 160), pixelScale: 1) { open, _ -> El<Bool> in
            var kit = Kit.neutral(dark: true)
            if let spring { kit.motion.disclosure = spring }
            return col().size(320, 160).dir(rtl ? .rtl : .ltr).child(
                Collapsible<Bool>("Details", isOpen: open).arrowAlways()
                    .child(text("Body")).build(kit).key("item")
            )
        }
        runtime.setSystemReducedMotion(reduced)
        return runtime
    }

    private func rotation(_ rt: Runtime<Bool>, at now: Double, rtl: Bool = false) throws -> Float {
        let frame = rt.frameSnapshot(at: now)
        var stack: [[Float]?] = []
        for command in frame.snapshot.commands {
            switch command {
            case .pushTransform(let transform): stack.append(transform)
            case .pushOpacityGroup, .pushClip: stack.append(nil)
            case .pop: _ = stack.popLast()
            case .icon(let icon):
                #expect(icon.name == "kit-triangle-right")
                let mirror = stack.reversed().compactMap { $0 }.first
                if rtl {
                    let matrix = try #require(mirror)
                    #expect(matrix.count == 6)
                    #expect(Array(matrix.prefix(4)) == [-1, 0, 0, 1])
                    #expect(abs(matrix[4] - (2 * icon.rect.x + icon.rect.z)) < 0.001)
                    #expect(abs(matrix[5]) < 0.00001)
                } else {
                    #expect(mirror == nil)
                }
                return icon.rotation
            default: break
            }
        }
        Issue.record("No disclosure icon in frame at \(now)")
        return .nan
    }

    @Test(arguments: [false, true], [false, true])
    func sameGlyphTurnsAndMirrorsWhileReducedMotionSnaps(rtl: Bool, reduced: Bool) throws {
        let rt = mount(rtl, reduced: reduced)
        let closeTarget: Float = 0
        let openTarget = Float.pi / 2
        let step = 1.0 / 60.0
        #expect(abs(try rotation(rt, at: 0, rtl: rtl)) < 0.0001)
        var now = 0.0
        for open in [true, false] {
            rt.update(at: now) { value, _ in value = open }
            now += step
            let target = open ? openTarget : closeTarget
            let first = try rotation(rt, at: now, rtl: rtl)
            if reduced {
                #expect(abs(first - target) < 0.0001)
            } else {
                now += step * 2
                let mid = try rotation(rt, at: now, rtl: rtl)
                #expect(mid > 0.05 && mid < openTarget - 0.05)
                for _ in 0..<60 {
                    now += step
                    rt.frame(at: now)
                }
                now += step
                let settled = try rotation(rt, at: now, rtl: rtl)
                #expect(abs(settled - target) < 0.001)
            }
        }
    }

    @Test func tokenControlsSettlingRate() throws {
        func sample(_ spring: Spring) throws -> Float {
            let rt = mount(spring: spring)
            rt.frame(at: 0)
            rt.update(at: 0) { value, _ in value = true }
            rt.frame(at: 1.0 / 60)
            return try rotation(rt, at: 3.0 / 60)
        }
        let instant = try sample(.none)
        let fast = try sample(Spring(duration: 0.15, bounce: 0))
        let slow = try sample(Spring(duration: 0.8, bounce: 0))
        #expect(abs(instant - .pi / 2) < 0.0001)
        #expect(fast > slow + 0.1)
        #expect(slow > 0.01)
        #expect(fast < .pi / 2 - 0.05)
    }

    @Test func localizedNamesDecorateTriggerAndRegionButLeaveVisibleTitleAlone() throws {
        let rt = Runtime(state: false, viewport: Vec2(400, 400), pixelScale: 1) { open, _ -> El<Bool> in
            let kit = Kit.neutral(dark: true)
            let normal = Collapsible<Bool>("Details", isOpen: open)
            let custom = Collapsible<Bool>("Transform", isOpen: open).a11yLabel("Expand transform controls")
            let rich = Collapsible<Bool>("Source", isOpen: open)
                .a11yLabel("Read lib.rs, 42 lines")
                .titleWith { _, _ in row().child(text("lib.rs")).child(text("42 lines")) }
            let blank = Collapsible<Bool>("Fallback", isOpen: open).a11yLabel(" \t ")
            return col().child(normal.child(text("One")).build(kit).key("normal"))
                .child(custom.child(text("Two")).build(kit).key("custom"))
                .child(rich.child(text("Three")).build(kit).key("rich"))
                .child(blank.child(text("Four")).build(kit).key("blank"))
        }
        func find(_ key: String, in node: AccessibilityNode) -> AccessibilityNode? {
            if node.id == key { return node }
            for child in node.children {
                if let match = find(key, in: child) { return match }
            }
            return nil
        }
        let expected = ["normal": "Details", "custom": "Expand transform controls",
                        "rich": "Read lib.rs, 42 lines", "blank": "Fallback"]
        for open in [false, true] {
            let t = open ? 0.1 : 0
            rt.update(at: t) { value, _ in value = open }
            let frame = rt.frameSnapshot(at: t)
            let tree = rt.accessibilityTree()
            for (key, label) in expected {
                let root = try #require(find(key, in: tree))
                #expect(find("trigger", in: root)?.label == label)
                if open {
                    let content = try #require(find("content", in: root))
                    #expect(content.label == label)
                    #expect(content.role == .region)
                } else {
                    #expect(find("content", in: root) == nil)
                }
            }
            let titleRuns = frame.snapshot.commands.compactMap { command -> String? in
                if case .text(let run) = command { return run.display }
                return nil
            }
            #expect(titleRuns.contains("Transform"))
            #expect(!titleRuns.contains("Expand transform controls"))
        }
    }
}
