import Foundation
import Testing
#if canImport(CoreText)
import CoreText
#endif
@testable import RuneKit
@testable import Rune
@testable import RuneMotion

/// Probes shared by the RollingText runtime suites (upstream `tests/integration/rolling_text.rs`
/// helpers: `columns`, `part`, `face`, `shown`, `roll`).
enum RollingTextProbe {
    /// The label's columns, leaving ones included, in tree order.
    static func columns<T>(_ rt: Runtime<T>, _ label: String) -> [ElementInfo] {
        let prefix = "\(label)."
        return rt.elements().filter { e in
            guard let k = e.key, k.hasPrefix(prefix) else { return false }
            return k.dropFirst(prefix.count).allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    static func part<T>(_ rt: Runtime<T>, _ column: ElementInfo, _ suffix: String) -> ElementInfo? {
        guard let k = column.key else { return nil }
        let key = k + suffix
        return rt.elements().first { $0.key == key }
    }

    /// The face a column shows in its slot: the wheel face nearest the slot, or a symbol's glyph.
    static func face<T>(_ rt: Runtime<T>, _ c: ElementInfo) -> String {
        guard let t = part(rt, c, ".t") else { return "" }
        if let text = t.text { return text }
        let prefix = "\(c.key ?? "").t."
        return rt.elements()
            .filter { $0.key?.hasPrefix(prefix) ?? false }
            .min { abs($0.rect[1] - c.rect[1]) < abs($1.rect[1] - c.rect[1]) }?
            .text ?? ""
    }

    /// What the label shows once its leaving columns are gone.
    static func shown<T>(_ rt: Runtime<T>, _ label: String) -> String {
        columns(rt, label).filter { !$0.exiting }.map { face(rt, $0) }.joined()
    }

    /// How far a wheel's reel has rolled up from its base, in lines (fractional while it rolls).
    static func roll<T>(_ rt: Runtime<T>, _ c: ElementInfo) -> Float {
        guard let reel = part(rt, c, ".t") else { return .nan }
        return (c.rect[1] - reel.rect[1]) / c.rect[3]
    }

    /// How far a path goes the wrong way: against its net travel, or out and back if it has none.
    static func wrongWay(_ xs: [Float]) -> Float {
        guard let first = xs.first, let last = xs.last else { return 0 }
        let net = last - first
        if abs(net) < 0.25 {
            return xs.map { abs($0 - first) }.max() ?? 0
        }
        let dir: Float = net > 0 ? 1 : -1
        let back = xs.map { (first - $0) * dir }.max() ?? 0
        let past = xs.map { ($0 - last) * dir }.max() ?? 0
        return max(max(back, past), 0)
    }
}

/// A runtime with its own clock (upstream `rt.frame(dt)` steps).
final class RollingTextClock<S>: @unchecked Sendable {
    let rt: Runtime<S>
    var now: Double = 0

    init(_ rt: Runtime<S>) {
        self.rt = rt
        _ = rt.frame(at: 0)
    }

    func frame(_ dt: Double) {
        now += dt
        _ = rt.frame(at: now)
    }

    func settle() {
        for _ in 0..<240 { frame(1.0 / 120.0) }
    }
}

/// Port of upstream `crates/rune-kit/tests/integration/rolling_text.rs` (0fe180b4b): RollingText as
/// rolling-number — wheels keyed by digit place, columns that slide, a new digit that holds below
/// its slot while room opens, and a spring that carries its velocity.
@Suite("RollingText Runtime Parity Tests")
struct RollingTextRuntimeParityTests {
    typealias P = RollingTextProbe

    struct S: Sendable {
        var text: String
        var reduced: Bool
        var trailing: Bool
    }

    private func with(_ text: String, reduced: Bool = false, trailing: Bool = false) -> RollingTextClock<S> {
        let kit = Kit.neutral(dark: true)
        let store = RollingTextStore()
        let rt = Runtime(state: S(text: text, reduced: reduced, trailing: trailing), viewport: Vec2(400, 120), pixelScale: 2.0, systemDark: true) { s, _ in
            var l = RollingText<S>(key: "n", value: s.text, kit: kit, store: store).font(kit.ty.mono).reducedMotion(s.reduced)
            if s.trailing { l = l.trailing() }
            let slot: El<S> = row().w(240).p(20).motion(RollingText<S>.rollingSpring)
            return col().child((s.trailing ? slot.justifyEnd() : slot).child(l.build()))
        }
        return RollingTextClock(rt)
    }

    private func retext(_ c: RollingTextClock<S>, _ text: String) {
        c.rt.update { s, _ in s.text = text }
    }

    @Test("a carry rolls every wheel one face up together and lands exactly")
    func aCarryRollsEveryWheelOneFaceUpTogetherAndLandsExactly() throws {
        let c = with("199")
        let cols = P.columns(c.rt, "n")
        try #require(cols.count == 3)
        let rest = cols.map { P.roll(c.rt, $0) }
        retext(c, "200")
        var paths: [[Float]] = Array(repeating: [], count: 3)
        for _ in 0..<120 {
            c.frame(1.0 / 120.0)
            let now = P.columns(c.rt, "n")
            try #require(now.count == 3, "no column comes or goes in a carry")
            for (i, col) in now.enumerated() {
                paths[i].append(P.roll(c.rt, col) - rest[i])
            }
        }
        for p in paths {
            #expect(zip(p, p.dropFirst()).allSatisfy { $1 >= $0 - 1e-4 }, "each wheel rolls only up: \(p)")
            #expect(abs(p.last! - 1.0) < 1e-3, "one face: \(p.last!)")
            #expect(p[3] > 0.05 && p[3] < 0.9, "and it rolls, not jumps: \(p[3])")
        }
        for f in 0..<120 {
            #expect(abs(paths[0][f] - paths[2][f]) < 1e-4 && abs(paths[1][f] - paths[2][f]) < 1e-4, "the wheels roll together, with no lag (frame \(f))")
        }
        #expect(P.shown(c.rt, "n") == "200")
        retext(c, "199")
        c.settle()
        #expect(P.shown(c.rt, "n") == "199", "and back down")
    }

    @Test("growing a digit holds it below its slot while room opens, then rises")
    func growingADigitHoldsItBelowItsSlotWhileRoomOpensThenRises() throws {
        let c = with("999")
        let x0 = try #require(P.columns(c.rt, "n").first).rect[0]
        retext(c, "1,000")
        c.frame(1.0 / 120.0)
        let cols = P.columns(c.rt, "n")
        try #require(cols.count == 5)
        let one = cols[0]
        let rise = { () -> Float in
            guard let r = P.part(c.rt, one, ".r") else { return .nan }
            return r.rect[1] - one.rect[1]
        }
        let h = one.rect[3]
        var ys: [Float] = [rise()]
        var comma: [Float] = []
        var leadX: [Float] = []
        for _ in 0..<90 {
            c.frame(1.0 / 120.0)
            ys.append(rise())
            let now = P.columns(c.rt, "n")
            try #require(now.count >= 3)
            comma.append(P.part(c.rt, now[1], ".t")?.opacity ?? .nan)
            leadX.append(now[2].rect[0])
        }
        // 14 % of 0.5 s is 70 ms: 8 frames at 120 Hz.
        // KNOWN CORE GAPS (Sources/Rune, reported to @s5-kit): Runtime applies `transitionMotion` only
        // after `scene.commit` (so a fresh node's entrance ignores the ENTRANCE tween), and a delayed
        // entrance (`enterDelay`) under a clipping ancestor lands when its delay ends. Together the new
        // 1 shows its hold frame, then lands instead of rising.
        withKnownIssue("core: transitionMotion before insert + enterDelay under a clip") {
            #expect(ys.prefix(8).allSatisfy { abs($0 - h) < 0.01 }, "the new 1 waits a line below: \(Array(ys.prefix(10)))")
            #expect(ys[12] < h - 0.5, "then rises: \(Array(ys.prefix(20)))")
        }
        #expect(zip(ys, ys.dropFirst()).allSatisfy { $1 <= $0 + 1e-3 }, "it only rises: \(Array(ys.prefix(20)))")
        #expect(abs(ys.last!) < 0.05, "and lands on the line")
        #expect(comma.prefix(7).allSatisfy { $0 < 0.01 }, "the comma waits for it: \(Array(comma.prefix(10)))")
        #expect(comma.last! > 0.99)
        #expect(abs(cols[0].rect[0] - x0) < 0.5, "the 1 opens where the 9 was")
        // Upstream's 10 pt is most of "1," in IBM Plex Mono; scale it to the measured advance.
        let room = TextMeasure.advance("1,", style: Kit.neutral(dark: true).ty.mono) * 0.64
        #expect(zip(leadX, leadX.dropFirst()).allSatisfy { $1 >= $0 - 0.01 } && leadX.last! > x0 + room, "the old 9 slides right: \(Array(leadX.prefix(12))) … \(leadX.last!) vs \(x0) + \(room)")
        c.settle()
        #expect(P.shown(c.rt, "n") == "1,000")
        retext(c, "999")
        c.settle()
        #expect(P.shown(c.rt, "n") == "999")
    }

    @Test("a shrinking number fades its leading digit in place")
    func aShrinkingNumberFadesItsLeadingDigitInPlace() throws {
        let c = with("10")
        let one = try #require(P.columns(c.rt, "n").first)
        retext(c, "9")
        var fades: [Float] = []
        for _ in 0..<60 {
            c.frame(1.0 / 120.0)
            if let col = P.columns(c.rt, "n").first(where: { $0.key == one.key }) {
                #expect(col.exiting && abs(col.rect[0] - one.rect[0]) < 0.01 && abs(col.rect[1] - one.rect[1]) < 0.01, "it fades where it was: \(col.rect)")
                fades.append(col.opacity)
            }
        }
        #expect(fades.count > 10 && zip(fades, fades.dropFirst()).allSatisfy { $1 <= $0 + 1e-4 }, "\(fades)")
        c.settle()
        #expect(P.shown(c.rt, "n") == "9")
    }

    @Test("a burst retargets from where the wheel is, with its velocity")
    func aBurstRetargetsFromWhereTheWheelIsWithItsVelocity() throws {
        let c = with("1")
        func ones() -> ElementInfo? { P.columns(c.rt, "n").filter { !$0.exiting }.last }
        let start = P.roll(c.rt, try #require(ones()))
        var ys: [Float] = []
        for (i, v) in ["2", "3", "4", "5", "14", "8"].enumerated() {
            retext(c, v)
            for _ in 0..<(i < 4 ? 17 : 18) {
                c.frame(1.0 / 120.0)
                ys.append(P.roll(c.rt, try #require(ones())) - start)
            }
        }
        c.settle()
        #expect(P.shown(c.rt, "n") == "8")
        let v = zip(ys, ys.dropFirst()).map { ($1 - $0) * 120.0 }
        let jerk = zip(v, v.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        // Retargeting only changes the pull: at most ω² × distance (20² × 9.5 rows) per second.
        #expect(jerk < 400.0 * 9.5 / 120.0 * 1.1, "no update kicks the reel: largest change \(jerk) rows/s in a frame")
        // 14 → 8 lands while the reel still rises toward 14: it carries on up before it turns.
        let turn = 4 * 17 + 18
        #expect(ys[turn] > ys[turn - 1], "the reel keeps its upward velocity through the reversal: \(Array(ys[(turn - 2)...(turn + 2)]))")
        let peak = ys.max() ?? 0
        #expect(peak < 13.0 && peak > 9.0, "5 → 14 heads up, 14 → 8 turns back down without overshooting far: \(peak)")
    }

    @Test("reduced motion lands wheels at once")
    func reducedMotionLandsWheelsAtOnce() {
        let c = with("0:30", reduced: true)
        retext(c, "0:29")
        c.frame(1.0 / 120.0)
        #expect(P.shown(c.rt, "n") == "0:29")
    }

    @Test("a trailing label grows to the left and its unit holds still")
    func aTrailingLabelGrowsToTheLeftAndItsUnitHoldsStill() throws {
        let c = with("9s", trailing: true)
        func sX() -> Float { P.columns(c.rt, "n").filter { !$0.exiting }.last?.rect[0] ?? .nan }
        let x0 = sX()
        retext(c, "10s")
        var drift: Float = 0
        for _ in 0..<90 {
            c.frame(1.0 / 120.0)
            drift = max(drift, abs(sX() - x0))
        }
        #expect(drift < 0.5, "the s holds still: \(drift)")
        c.settle()
        #expect(P.shown(c.rt, "n") == "10s")
        retext(c, "100s")
        c.settle()
        #expect(P.shown(c.rt, "n") == "100s")
    }

    @Test("the label reads as text in lookups")
    func theLabelReadsAsTextInLookups() {
        let c = with("Import 3 items")
        func byText(_ text: String) -> String? { c.rt.elements().first { $0.text == text }?.key }
        // KNOWN CORE GAP (reported to @s5-kit): Swift's ElementInfo.text doesn't fall back to the
        // label for a role-text element without text of its own (upstream runtime/elements.rs:442).
        withKnownIssue("core: ElementInfo.text from a role-text label") {
            #expect(byText("Import 3 items") == "n")
            retext(c, "Importing…")
            c.frame(0.0)
            #expect(byText("Importing…") == "n")
        }
        #expect(byText("Import 3 items") == nil)
        #expect(c.rt.element(byKey: "n")?.label == "Importing…")
    }

    @Test("a rolled label is as wide as the same string set as one text")
    func aRolledLabelIsAsWideAsTheSameStringSetAsOneText() throws {
        struct Pair: Sendable { var text: String; var font: TextStyle }
        let kit = Kit.neutral(dark: true)
        // As upstream loads them: Inter and IBM Plex Mono, by name (both ship in Rune's resources).
        #expect(DefaultFonts.registerIfNeeded())
        let plex = TextStyle(size: 11, weight: 400).mono().family(.named(DefaultFonts.monoFamily))
        let inter = TextStyle(size: 13, weight: 400).family(.named(DefaultFonts.sansFamily))
        for (label, font) in [("Copy password", plex), ("Copy password", inter), ("AVATAR Tokyo, WAVE", inter), ("$1,240.50", inter), ("Used 12 tools", inter)] {
            let store = RollingTextStore()
            let rt = Runtime(state: Pair(text: label, font: font), viewport: Vec2(600, 120), pixelScale: 2.0, systemDark: true) { s, _ in
                col().p(20)
                    .child(row().child(RollingText<Pair>(key: "pair", value: s.text, font: s.font, kit: kit, store: store).build()))
                    .child(row().child(Rune.text(s.text).font(s.font).key("plain")))
            }
            _ = rt.frame(at: 0.0)
            let rolled = try #require(rt.presented("pair")).rect[2]
            let plain = try #require(rt.presented("plain")).rect[2]
            #expect(abs(rolled - plain) <= 0.5, "\(label): rolled \(rolled) vs one text \(plain)")
            #expect(P.shown(rt, "pair") == label)
        }
    }

    /// A count that mounts with a fade and changes soon after rolls its wheel.
    @Test("a digit changing soon after the label fades in rolls")
    func aDigitChangingSoonAfterTheLabelFadesInRolls() throws {
        struct FadeState: Sendable { var label: String; var shown: Bool }
        let kit = Kit.neutral(dark: true)
        for wait in [0.5, 1.0] {
            let store = RollingTextStore()
            let rt = Runtime(state: FadeState(label: "Used 1", shown: false), viewport: Vec2(400, 100), pixelScale: 2.0, systemDark: true) { s, _ in
                var r: El<FadeState> = row().key("trigger").h(28.0)
                if s.shown {
                    r = r.child(RollingText<FadeState>(key: "count", value: s.label, kit: kit, store: store).font(kit.ty.body).build())
                }
                return col().wFull().child(r)
            }
            let c = RollingTextClock(rt)
            rt.update { s, _ in s.shown = true }
            for _ in 0..<Int(wait * 120.0) { c.frame(1.0 / 120.0) }
            #expect((rt.presented("count")?.opacity ?? 0) > 0.99, "the label has faded in")
            let wheel = try #require(P.columns(rt, "count").last)
            let before = P.roll(rt, wheel)
            rt.update { s, _ in s.label = "Used 2" }
            c.frame(1.0 / 60.0)
            let mid = P.roll(rt, try #require(P.columns(rt, "count").last)) - before
            #expect(mid > 0.02 && mid < 0.9, "wait \(wait)s: the wheel rolls: \(mid)")
            c.settle()
            #expect(P.shown(rt, "count") == "Used 2")
        }
    }

    @Test("inside a growth row its width springs under animateLayout")
    func insideAGrowthRowItsWidthSpringsUnderAnimateLayout() throws {
        struct GrowthRowState: Sendable { var label: String; var animate: Bool; var fresh: Bool }
        let kit = Kit.neutral(dark: true)
        for animate in [false, true] {
            let store = RollingTextStore()
            let rt = Runtime(state: GrowthRowState(label: "Used 1 tool", animate: animate, fresh: false), viewport: Vec2(400, 100), pixelScale: 2.0, systemDark: true) { s, _ in
                func rowOf(_ key: String, _ label: String) -> El<GrowthRowState> {
                    let r: El<GrowthRowState> = row().key("trigger").h(28.0)
                        .child(RollingText<GrowthRowState>(key: key, value: label, kit: kit, store: store).font(kit.ty.body).build())
                        .child(el().key("\(key)-chevron").size(14.0, 14.0))
                    return s.animate ? r.animateLayout() : r
                }
                var stack: El<GrowthRowState> = col().wFull().growth(GrowthSpec())
                    .child(col().key("r0").wFull().child(rowOf("count", s.label)))
                if s.fresh {
                    stack = stack.child(col().key("r1").wFull().child(rowOf("fresh", "Used 1 tool")))
                }
                return stack
            }
            let c = RollingTextClock(rt)
            let chevronX = { () throws -> Float in try #require(rt.element(byKey: "count-chevron")).rect[0] }
            let from = try chevronX()
            rt.update { s, _ in s.label = "Used 12 tools"; s.fresh = true }
            var xs: [Float] = []
            for f in 0..<120 {
                c.frame(1.0 / 120.0)
                if f == 0 {
                    #expect(
                        P.columns(rt, "fresh").allSatisfy { $0.opacity == 1.0 },
                        "a newly mounted growth row's columns ride the row instead of entering"
                    )
                }
                xs.append(try chevronX())
            }
            let to = xs.last!
            #expect(to > from + 10.0, "the label widens: \(from) → \(to)")
            let step = zip(xs, xs.dropFirst()).map { abs($1 - $0) }.reduce(abs(xs[0] - from), max)
            if animate {
                #expect(step < (to - from) / 4.0, "the width springs: a \(step)pt step of \(to - from)")
            } else {
                #expect(step > (to - from) * 0.9, "a growth row's contents snap by default: \(step)pt")
            }
        }
    }

    /// A header's usage group: context and cost as trailing labels in a row that slides.
    struct Usage: Sendable { var cents: Int; var tokens: Int }

    static func usageRuntime(store: RollingTextStore = RollingTextStore()) -> Runtime<Usage> {
        let kit = Kit.neutral(dark: true)
        let font = TextStyle(size: 12.0, weight: 440.0).lh(16.0).features("'tnum' 1")
        return Runtime(state: Usage(cents: 42, tokens: 12_345), viewport: Vec2(400, 80), pixelScale: 2.0, systemDark: true) { s, _ in
            func label(_ key: String, _ t: String) -> El<Usage> {
                RollingText<Usage>(key: key, value: t, kit: kit, store: store).font(font).duration(0.36).trailing().build()
            }
            let tokens = s.tokens >= 1_000 ? String(format: "%.1fK", Double(s.tokens) / 1e3) : "\(s.tokens)"
            return row().key("header").w(300.0).h(32.0).px(10.0).gap(8.0).itemsCenter()
                .child(row().itemsCenter().shrink(1.0).minW(0).child(
                    Rune.text("Refactor the session list so pinned rows keep their place").font(TextStyle(size: 13.0, weight: 530.0)).ellipsis()
                ))
                .child(spacer())
                .child(row().key("usage").gap(6.0).itemsCenter().motion(RollingText<Usage>.rollingSpring)
                    .child(el().key("ring").size(14.0, 14.0))
                    .child(label("ctx", tokens))
                    .child(label("cost", String(format: "$%d.%02d", s.cents / 100, s.cents % 100))))
        }
    }

    /// The cost rises past a round number in a sliding usage group: every column holds its place
    /// or moves one way; none drifts out and back.
    @Test("trailing labels in a sliding row never reverse")
    func trailingLabelsInASlidingRowNeverReverse() throws {
        let rt = Self.usageRuntime()
        let c = RollingTextClock(rt)
        let before = try #require(rt.presented("cost")).rect[0]
        for (cents, tokens) in [(7, 1_400), (996, 98_000)] {
            rt.update { s, _ in s.cents += cents; s.tokens += tokens }
            var paths: [(String, [Float])] = []
            for _ in 0..<120 {
                c.frame(1.0 / 120.0)
                for col in P.columns(rt, "cost") + P.columns(rt, "ctx") {
                    let key = col.key ?? ""
                    if let i = paths.firstIndex(where: { $0.0 == key }) {
                        paths[i].1.append(col.rect[0])
                    } else {
                        paths.append((key, [col.rect[0]]))
                    }
                }
            }
            for (key, xs) in paths {
                let w = P.wrongWay(xs)
                #expect(w < 0.5, "\(key) goes \(w) pt the wrong way: \(Array(xs.prefix(30)))")
            }
        }
        #expect(try #require(rt.presented("cost")).rect[0] < before - 5.0, "the cost widens to the left")
        #expect(P.shown(rt, "cost") == "$10.45")
    }

    @Test("rolling-number motion gate")
    func rollingNumberMotionGate() {
        func gateRow(_ name: String, _ steps: [String], _ gap: Double) -> (String, MotionGateGate.Job) {
            ("rolling-number/\(name)", {
                let kit = Kit.neutral(dark: true)
                let store = RollingTextStore()
                let rt = Runtime(state: S(text: steps[0], reduced: false, trailing: false), viewport: Vec2(400, 120), pixelScale: 2.0, systemDark: true) { s, _ in
                    let l = RollingText<S>(key: "n", value: s.text, kit: kit, store: store).font(kit.ty.mono)
                    return col().child(row().w(240).p(20).motion(RollingText<S>.rollingSpring).child(l.build()))
                }
                _ = rt.frame(at: 0.0)
                let r = MotionGateRun(rt, hz: 120.0)
                r.idle(0.3)
                r.step()
                for s in steps.dropFirst() {
                    r.act(s) { rt in rt.update { st, _ in st.text = s } }
                    r.play(gap)
                }
                r.play(0.8)
                return r.rec
            })
        }
        let cells = MotionGateGate.run([
            gateRow("carry", ["9", "10", "9", "199", "200"], 0.7),
            gateRow("thousands", ["999", "1,000", "999"], 0.7),
            gateRow("currency", ["$9.99", "$10.00", "$1,240.50", "$980.25", "+$42.10", "-$42.10"], 0.7),
            gateRow("burst", ["1", "2", "3", "4", "5", "14", "8"], 0.14),
            gateRow("inline", ["Used 1 tool", "Used 2 tools", "Used 12 tools", "2 files, 1 search", "14 files, 3 searches"], 0.7),
        ])
        let report = MotionGateGate.reportRows(cells, rows: [
            MotionGateAllowRow(
                "ink-overlap",
                "",
                "rolling-number/",
                "rolling-number's layout: a new column opens where its neighbour was and slides out while a leaving one fades where it stood, so glyphs cross for a few frames"
            ),
        ])
        #expect(report.failing == 0, "\(report.text)")
    }
}
