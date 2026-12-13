import Testing
@testable import RuneKit
@testable import Rune

@Suite("Rolling label memory and paint", .serialized)
struct RollingTextIsolationTests {
    @Test("A lone matching grapheme can stay only at the label's anchored position")
    func proseShift() {
        func kept(_ old: String, _ next: String, trailing: Bool = false) -> String {
            let glyphs = next.map(String.init)
            let matches = RollingTextMemory.diff(old: old.map(String.init), new: glyphs, trailing: trailing)
            return zip(glyphs, matches).map { $1 == nil ? "_" : $0 }.joined()
        }
        #expect(kept("Copy password", "Copied, clears in ") == "Cop_______________")
        #expect(kept("ab:x", "cd:y") == "__:_")
        #expect(kept("ab:x", "c:y") == "___")
        #expect(kept("ab:x", "c:y", trailing: true) == "_:_")
        #expect(kept("hello world", "hi world") == "h_ world")
        #expect(kept("hello world", "hi world", trailing: true) == "h_ world")
    }

    @Test("Changing an instruction to a countdown cannot slide isolated letters across the label")
    func copyPassword() throws {
        let labels = RollingTextLabels()
        func plan(_ text: String) -> [RollingTextMemory.Col] {
            labels.plan(key: "password", text: text, font: TextStyle(size: 14), opts: .init()).cols
        }
        let before = plan("Copy password")
        let after = plan("Copied, clears in 0:30")
        let old = Dictionary(uniqueKeysWithValues: before.map { ($0.token, $0) })
        let stayed = after.filter { old[$0.token] != nil }
        #expect(stayed.map(\.text).joined() == "Cop")
        for col in stayed {
            let previous = try #require(old[col.token])
            #expect(!col.enters)
            #expect(abs(col.x - previous.x) < 0.01)
        }
        let a = try #require(before.first { $0.text == "a" })
        #expect(!after.contains { $0.id == a.id })
        for c in ["a", "s"] {
            let arrived = try #require(after.first { $0.text == c })
            #expect(arrived.enters)
        }
        #expect(after.filter(\.replaces).allSatisfy { abs($0.dx) < 20 })
    }

    @Test("Changing Unicode encoding preserves byte offsets, including on a no-op plan")
    func sourceOffsets() throws {
        let labels = RollingTextLabels(maxLabels: .max, maxBytes: 320)
        func plan(_ text: String) -> [RollingTextMemory.Col] {
            labels.plan(key: "unicode", text: text, font: TextStyle(size: 14), opts: .init()).cols
        }
        #expect(plan("é9").map(\.at) == [0, 2])
        let changed = plan("e\u{301}9")
        #expect(changed.map(\.at) == [0, 3])
        let same = plan("e\u{301}9")
        #expect(same.map(\.at) == [0, 3])
        #expect(same.map(\.id) == changed.map(\.id))
        #expect(same.allSatisfy { !$0.enters && !$0.replaces && $0.dx == 0 })
        _ = plan("twelve chars")
        #expect(labels.stored.labels == 1)
    }

    @Test("Grouped digits and fractions compare after right-padding with zero")
    func trends() throws {
        for (old, next, expected) in [("1.2", "1.5", 1), ("1.2", "1.20", 0), ("1.2", "1.25", 1),
                                       ("$1,234.50", "$1,234.501", 1), ("$1,234.501", "$1,234.5", -1)] {
            let a = try #require(RollingTextTokens.split(old).numbers.first)
            let b = try #require(RollingTextTokens.split(next).numbers.first)
            #expect(a.trend(b) == expected)
            #expect(b.trend(a) == -expected)
        }
        #expect(RollingTextTokens.split("1\r\n2").tokens.map(\.at) == [0, 1, 3])
        #expect(RollingTextWheel.blurBeats(rows: 1, duration: .infinity).smear == nil)
        #expect(RollingTextWheel.blurBeats(rows: 1, duration: .greatestFiniteMagnitude).sharp == nil)
        #expect(RollingTextWheel.faceString(-12) == "8")
    }

    private final class Probe {
        var label: RollingTextLabels?
        var wheel: RollingTextMemory.Wheel?
    }

    @Test("The default store resolves in the active runtime, even when captured before building")
    func separateWindows() throws {
        let shared = RollingTextStore.shared
        func make(_ value: String, _ probe: Probe, store: RollingTextStore) -> Runtime<String> {
            Runtime(state: value, viewport: Vec2(240, 60)) { text, _ in
                let labels = store.labels
                let plan = labels.plan(key: "counter", text: text, font: TextStyle(size: 13), opts: .init())
                probe.label = labels
                probe.wheel = plan.cols.first?.wheel
                return Rune.text(text)
            }
        }
        let left = Probe()
        let right = Probe()
        let a = make("1", left, store: shared)
        let b = make("5", right, store: shared)
        _ = a.frame(at: 0)
        _ = b.frame(at: 0)
        let first = try #require(left.label)
        #expect(first !== right.label)
        #expect(left.wheel?.base == 1)
        #expect(right.wheel?.base == 5)
        #expect(left.wheel?.rolls == 0)
        #expect(right.wheel?.rolls == 0)
        a.rest(at: 0)
        a.update { value, _ in value = "2" }
        _ = a.frame(at: 0)
        #expect(first === left.label)
        #expect(left.wheel?.base == 1)
        #expect(left.wheel?.target == 2)
        #expect(left.wheel?.moved == 1)
        #expect(left.wheel?.rolls == 1)
        b.update { value, _ in value = "6" }
        _ = b.frame(at: 0)
        #expect(right.wheel?.base == 5)
        #expect(right.wheel?.target == 6)
        #expect(right.wheel?.moved == 1)
        #expect(right.wheel?.rolls == 1)
        let persisted = RollingTextStore()
        let c = make("1", left, store: persisted)
        let d = make("4", right, store: persisted)
        _ = c.frame(at: 0)
        _ = d.frame(at: 0)
        #expect(left.label === right.label)
        #expect(right.wheel?.base == 1)
        #expect(right.wheel?.target == 4)
    }

    @Test("Rolling and plain digits settle to exactly the same device baseline")
    func fractionalBaselines() throws {
        let font = TextStyle(size: 13, weight: 440).lh(16)
        let kit = Kit.neutral(dark: true)
        for scale: Float in [1, 1.1, 1.25, 1.3333334, 1.5, 1.6666666, 1.75, 1.8, 2] {
            let rt = Runtime<String>(state: "9", viewport: Vec2(240, 80), pixelScale: scale) { value, _ in
                let reel = RollingText<String>(key: "odo", value: value, kit: kit)
                    .font(font).color(.white).build()
                let plain: El<String> = text(value).key("plain").font(font.features("'tnum' 1")).color(.white)
                let line: El<String> = row().key("line").h(28).gap(12).centerY().child(reel).child(plain)
                return col().size(240, 80).pt(20.25).child(line)
            }
            var step = 0
            _ = rt.renderFrame(at: 0)
            for next in ["10", "11", "12", "11"] {
                rt.update { value, _ in value = next }
                for _ in 0..<79 {
                    _ = rt.renderFrame(at: Double(step) / 60)
                    step += 1
                }
                let frame = rt.renderFrame(at: Double(step) / 60)
                let plain = try #require(rt.elements().first { $0.key == "plain" })
                let split = plain.rect[0] * scale - 2
                let digits = frame.instances.filter { $0.params.y == KIND_GLYPH && $0.fill.w > 0.5 }
                let rolledY = digits.filter { $0.rect.x < split }.map { $0.rect.y }
                let plainY = digits.filter { $0.rect.x >= split }.map { $0.rect.y }
                #expect(rolledY.count == 2, "scale \(scale), next \(next)")
                #expect(plainY.count == 2, "scale \(scale), next \(next)")
                #expect(rolledY == plainY, "scale \(scale), next \(next)")
            }
        }
    }
}
