import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Screencast keycaps and pointer feedback", .serialized)
struct HeadlessInputOverlayTests {
    @Test func explicitAndPlatformPrimaryShortcutsRemainDistinct() {
        var caps = Keycaps()
        caps.chord(at: 0, spec: "cmd+space")
        caps.chord(at: 0.1, spec: "mod+k")
        caps.chord(at: 0.2, spec: "printscreen")
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        let primary = "⌘"
        #else
        let primary = "⌃"
        #endif
        #expect(caps.visible(at: 0.2).map(\.label) == ["⌘␣", primary + "K", "PrtSc"])
        caps.chord(at: 0.3, spec: "ctrl+printscreen")
        caps.chord(at: 0.6, spec: "ctrl+printscreen")
        #expect(caps.visible(at: 0.6).map(\.label) == [primary + "K", "PrtSc", "⌃PrtSc ×2"])
        caps.chord(at: 1.7, spec: "ctrl+printscreen")
        #expect(caps.visible(at: 1.8).map(\.label) == ["⌃PrtSc ×2", "⌃PrtSc"])
        caps.key(at: 1.9, event: KeyEvent(key: .modifier(.shiftLeft, pressed: false)))
        #expect(caps.visible(at: 3.3).isEmpty)
    }

    @Test func physicalKeyLabelsUseTheWholeShortcutTableAndNeverBecomeTextBursts() throws {
        let keys: [(PhysicalKeyCode, String)] = [
            (.keyA, "A"), (.keyK, "K"), (.keyZ, "Z"), (.digit8, "8"), (.bracketRight, "]"),
            (.space, "␣"), (.f24, "F24"), (.printScreen, "PrtSc"), (.arrowDown, "↓")
        ]
        var caps = Keycaps()
        for (i, pair) in keys.enumerated() {
            let time = Double(i) / 100
            let physical = try ParsedShortcut.fromPhysicalKey(pair.0)
            caps.chord(at: time, physical: physical)
            let cap = try #require(caps.visible(at: time).last)
            #expect(cap.label == pair.1, "\(pair.0)")
            #expect(cap.id == UInt64(i))
        }
    }

    @Test func typedUnicodeUsesTheMostRecentTwentyThreeScalars() {
        var caps = Keycaps()
        caps.key(at: 0, event: KeyEvent(key: .text(" \n\t")))
        #expect(caps.visible(at: 0).first?.label == "␣␣␣")
        let combined = String(repeating: "x\u{301}", count: 13)
        caps.key(at: 2, event: KeyEvent(key: .text(combined)))
        #expect(caps.visible(at: 2).first?.label == "…" + String(combined.unicodeScalars.suffix(23)))
    }

    @Test func leavingBadgeCollapsesWithoutOverlappingNextBadge() throws {
        let overlay = HeadlessInputOverlay()
        let args = try ToolingArgs.parseChecked(["--keys", "bottom-left", "--keys-theme", "dark", "--scale", "1"])
        func press(_ key: Key, _ t: Double) {
            overlay.note(ScriptStep(t: t, position: .xy(0, 0), action: .keyDown(KeyEvent(key: key))),
                         point: .zero, time: t)
        }
        func frame(_ t: Double) {
            overlay.advance(viewport: Vec2(400, 300), args: args, at: t, dark: true, srgbBlend: true)
        }
        press(.escape, 0)
        press(.enter, 0.1)
        press(.tab, 0.2)
        var time = 0.2
        for _ in 0..<45 {
            time += 1.0 / 60
            frame(time)
        }
        let height = try #require(overlay.presented("cap-0"))[3]
        #expect(height > 20)
        press(.arrowDown, time)
        var collapsed = false
        for i in 0..<30 {
            time += 1.0 / 60
            frame(time)
            guard let first = overlay.presented("cap-0") else { break }
            let second = try #require(overlay.presented("cap-1"))
            #expect(first[1] + first[3] <= second[1] + 0.5, "Overlap on frame \(i) between \(first) and \(second)")
            if first[3] < height * 0.7 { collapsed = true }
        }
        #expect(collapsed)
    }

    @Test func labelsRenderRealGlyphsOverTransparentContent() throws {
        func image(_ key: String) throws -> Frame {
            let overlay = HeadlessInputOverlay()
            let args = try ToolingArgs.parseChecked(["--keys", "top-left", "--scale", "1"])
            let step = ScriptStep(t: 0, position: .xy(0, 0), action: .keyDown(KeyEvent(key: .text(key))))
            overlay.note(step, point: .zero, time: 0)
            overlay.advance(viewport: Vec2(140, 80), args: args, at: 0, dark: true, srgbBlend: true)
            return try overlay.paint(Frame(width: 140, height: 80, rgba: [UInt8](repeating: 0, count: 140 * 80 * 4)))
        }
        let a = try image("2")
        let b = try image("8")
        #expect(a.rgba != b.rgba)
        #expect(a.pixel(x: 0, y: 0).w == 0)
        #expect(a.pixel(x: 41, y: 40).w > 220)
    }

    @Test func pointerFeedbackEntersAndLeavesItsOwnLayer() throws {
        let overlay = HeadlessInputOverlay()
        let args = try ToolingArgs.parseChecked(["--pointer", "--scale", "1"])
        let point = Vec2(80, 36)
        overlay.note(ScriptStep(t: 0, position: .xy(80, 36), action: .down(.primary, Mods())), point: point, time: 0)
        overlay.advance(viewport: Vec2(120, 72), args: args, at: 0, dark: false, srgbBlend: false)
        let image = try #require(try overlay.texture())
        #expect(image.pixel(x: 80, y: 36).w > 0 && image.pixel(x: 10, y: 10).w == 0)
        for i in 1...80 {
            overlay.advance(viewport: Vec2(120, 72), args: args, at: Double(i) / 60, dark: false, srgbBlend: false)
        }
        #expect(overlay.presented("ripple-0") == nil)
    }
}
