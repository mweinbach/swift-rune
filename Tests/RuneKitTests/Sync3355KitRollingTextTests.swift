import Foundation
import Testing
@testable import RuneKit
@testable import Rune
@testable import RuneMotion

/// Port of upstream `crates/rune-kit/src/containers/rolling_text/tests.rs` (0fe180b4b): tokens keyed
/// by place, rolling-number's wheel, cascade and spring, and the label memory's plans.
@Suite("Sync3355 Kit RollingText: tokens, wheels and memory (rolling_text/tests.rs)")
struct Sync3355KitRollingTextTests {
    private static let opts = RollingTextMemory.Opts(duration: 0.5, stagger: nil, cascade: .outward, trailing: false, flip: false, reduced: false)
    private static let font = TextStyle(size: 13.0, weight: 400.0)

    private func keys(_ text: String) -> [String] {
        RollingTextTokens.split(text).tokens.map { $0.key.isEmpty ? "'\($0.text)'" : $0.key }
    }

    @Test("digits are keyed by place around the decimal point")
    func digitsAreKeyedByPlaceAroundTheDecimalPoint() {
        #expect(keys("5") == ["n0d0"])
        #expect(keys("15") == ["n0d1", "n0d0"])
        #expect(keys("$9.9") == ["n0c$", "n0d0", "n0p", "n0d-1"])
        #expect(keys("$10.9") == ["n0c$", "n0d1", "n0d0", "n0p", "n0d-1"])
        #expect(keys("1,000") == ["n0d3", "n0g3", "n0d2", "n0d1", "n0d0"])
        #expect(keys("-$42.10") == ["n0s-", "n0c$", "n0d1", "n0d0", "n0p", "n0d-1", "n0d-2"])
        #expect(keys("+$42.10")[0] == "n0s+")
    }

    @Test("prose around numbers is literal and numbers count from the left")
    func proseAroundNumbersIsLiteralAndNumbersCountFromTheLeft() {
        #expect(keys("Used 12 tools") == ["'U'", "'s'", "'e'", "'d'", "' '", "n0d1", "n0d0", "' '", "'t'", "'o'", "'o'", "'l'", "'s'"])
        #expect(keys("0:30") == ["n0d0", "':'", "n1d1", "n1d0"])
        #expect(Array(keys("2 files, 1 search").prefix(3)) == ["n0d0", "' '", "'f'"])
        #expect(keys("2 files, 1 search").contains("n1d0"), "a comma before a space is prose")
        #expect(keys("1,2") == ["n0d0", "','", "n1d0"], "a group needs three digits")
        #expect(keys("x-1")[1] == "'-'", "a hyphen after a word is no sign")
        #expect(keys("v1.2.3") == ["'v'", "n0d0", "n0p", "n0d-1", "'.'", "n1d0"])
    }

    @Test("magnitude trend ignores sign like rolling-number")
    func magnitudeTrendIgnoresSignLikeRollingNumber() {
        func m(_ t: String) -> RollingTextTokens.Magnitude { RollingTextTokens.split(t).numbers[0] }
        #expect(m("9").trend(m("10")) == 1)
        #expect(m("1,000").trend(m("999")) == -1)
        #expect(m("$9.99").trend(m("$10.00")) == 1)
        #expect(m("1.5").trend(m("1.50")) == 0)
        #expect(m("-5").trend(m("-6")) == 1, "a negative number growing rolls up, as its digits do")
        #expect(m("+$42.10").trend(m("-$42.10")) == 0)
    }

    @Test("wheels roll only the way the number moves")
    func wheelsRollOnlyTheWayTheNumberMoves() {
        #expect(RollingTextWheel.rollTarget(9, 0, 1) == 10, "9 → 10: one face up")
        #expect(RollingTextWheel.rollTarget(0, 9, -1) == -1, "0 → 9 counting down: one face down")
        #expect(RollingTextWheel.rollTarget(5, 5, 1) == 5, "an unchanged digit holds")
        #expect(RollingTextWheel.rollTarget(14, 8, -1) == 8)
        #expect(RollingTextWheel.rollTarget(3, 7, 1) == 7)
        #expect(RollingTextWheel.rollTarget(3, 7, -1) == -3)
        #expect(RollingTextWheel.rollTarget(2, 9, 0) == -1, "no direction: the short way")
        #expect(RollingTextWheel.face(-1) == "9")
        #expect(RollingTextWheel.face(23) == "3")
    }

    @Test("new glyphs cascade outward from the digits that stay")
    func newGlyphsCascadeOutwardFromTheDigitsThatStay() {
        #expect(RollingTextWheel.entryRanks([false, false, true, true], .outward) == [2, 1, 0, 0])
        #expect(RollingTextWheel.entryRanks([true, false, false, true], .outward) == [0, 1, 1, 0])
        #expect(RollingTextWheel.entryRanks([false, false, false], .outward) == [1, 2, 3], "left to right when nothing stays")
        #expect(RollingTextWheel.entryRanks([false, true, false], .end) == [2, 0, 1])
        #expect(RollingTextWheel.entryRanks([false, true, false], .none) == [1, 0, 1])
    }

    @Test("new columns slide from the next kept edge and trailing ones from the end")
    func newColumnsSlideFromTheNextKeptEdgeAndTrailingOnesFromTheEnd() {
        let pos: (String) -> (Float, Float)? = { k in
            switch k {
            case "a": return (0.0, 10.0)
            case "b": return (10.0, 10.0)
            default: return nil
            }
        }
        let starts = RollingTextWheel.collapse(["x", "a", "y", "b", "z"], pos, edge: 0.0)
        #expect(starts == [0.0, nil, 10.0, nil, 20.0])
        #expect(RollingTextWheel.collapse(["x"], { _ in nil }, edge: -30.0) == [-30.0])
    }

    @Test("the entrance holds for fourteen percent then rises without overshoot")
    func theEntranceHoldsForFourteenPercentThenRisesWithoutOvershoot() {
        let e = RollingTextWheel.entrance
        #expect(e.count == 49)
        #expect(e.prefix { $0.x <= RollingTextWheel.hold }.allSatisfy { $0.y == 0.0 }, "holds below the slot")
        #expect(zip(e, e.dropFirst()).allSatisfy { $1.y >= $0.y && $1.x > $0.x }, "rises monotonically")
        #expect(e[48] == Vec2(1.0, 1.0))
    }

    @Test("the spring is rolling-number's critically damped curve")
    func theSpringIsRollingNumbersCriticallyDampedCurve() {
        let s = RollingTextWheel.spring(0.5)
        #expect(abs(s.omega - 20.0) < 1e-3 && s.bounce == 0.0)
        #expect(abs(RollingTextWheel.durationOf(RollingText<Int>.rollingSpring) - 0.5) < 1e-5)
        // x(t) = (d + 10d·t)·e^(−10t) in durations, from rest.
        for t: Float in [0.1, 0.25, 0.5] {
            let x = s.sample(from: 1.0, velocity: 0.0, target: 0.0, at: t * 0.5).position
            let want = (1.0 + 10.0 * t) * expf(-10.0 * t)
            #expect(abs(x - want) < 1e-3, "t \(t): \(x) vs \(want)")
        }
    }

    private func plan(_ labels: RollingTextLabels, _ key: String, _ text: String) -> RollingTextMemory.Plan {
        labels.plan(key: key, text: text, font: Self.font, opts: Self.opts)
    }

    private func wheelOf(_ p: RollingTextMemory.Plan, _ token: String) throws -> RollingTextMemory.Wheel {
        try #require(p.cols.first { $0.token == token }?.wheel)
    }

    @Test("a carry rolls every changed wheel one face up together")
    func aCarryRollsEveryChangedWheelOneFaceUpTogether() throws {
        let labels = RollingTextLabels()
        _ = plan(labels, "carry", "199")
        let p = plan(labels, "carry", "200")
        for (place, moved) in [("n0d2", Int64(1)), ("n0d1", 1), ("n0d0", 1)] {
            let w = try wheelOf(p, place)
            #expect(w.moved == moved && w.delay == 0.0, "\(place)")
        }
        #expect(p.cols.allSatisfy { !$0.enters && $0.delay == 0.0 }, "the digits that stay roll together, with no lag")
        let back = plan(labels, "carry", "199")
        #expect(try wheelOf(back, "n0d0").moved == -1, "and back down one face")
    }

    @Test("growing past a thousand keeps the wheels and brings a digit and a separator")
    func growingPastAThousandKeepsTheWheelsAndBringsADigitAndASeparator() {
        let labels = RollingTextLabels()
        _ = plan(labels, "grow", "999")
        let p = plan(labels, "grow", "1,000")
        let entering = p.cols.filter(\.enters).map(\.token)
        #expect(entering == ["n0d3", "n0g3"])
        let one = p.cols[0]
        #expect(one.dx == 0.0, "the new 1 slides out from where the old 9 was: the left edge")
        let comma = p.cols[1]
        let oneW = TextMeasure.advance("1", style: Self.font)
        #expect(abs(comma.dx + oneW) < 0.01, "the comma slides out from there too: \(comma.dx) vs \(oneW)")
        #expect(comma.delay == 0.0, "the comma sits next to the 9s that stay; it waits only for the hold")
        #expect(one.delay > 0.0 && one.delay <= 0.5 * 0.3, "the 1 cascades after it: \(one.delay)")
        #expect(p.cols.filter { $0.wheel?.moved == 1 }.count == 3)
    }

    @Test("unchanged digits hold and decimals keep their places")
    func unchangedDigitsHoldAndDecimalsKeepTheirPlaces() throws {
        let labels = RollingTextLabels()
        _ = plan(labels, "cash", "$9.9")
        let p = plan(labels, "cash", "$10.9")
        #expect(try wheelOf(p, "n0d-1").moved == 0, ".9 holds")
        #expect(try wheelOf(p, "n0d0").moved == 1, "9 → 0 rolls one face up")
        #expect(try #require(p.cols.first { $0.token == "n0d1" }).enters)
    }

    @Test("a changed sign crossfades in its role")
    func aChangedSignCrossfadesInItsRole() throws {
        let labels = RollingTextLabels()
        _ = plan(labels, "sign", "+$42.10")
        let p = plan(labels, "sign", "-$42.10")
        let minus = try #require(p.cols.first { $0.token == "n0s-" })
        #expect(minus.enters && minus.replaces && abs(minus.dx) < 0.01, "the minus crossfades where the plus was")
        #expect(p.kiss)
        #expect(p.cols.compactMap(\.wheel).allSatisfy { $0.moved == 0 }, "the digits hold")
    }

    @Test("a plural s fades in and the count rolls")
    func aPluralSFadesInAndTheCountRolls() throws {
        let labels = RollingTextLabels()
        _ = plan(labels, "plural", "Used 1 tool")
        let p = plan(labels, "plural", "Used 2 tools")
        #expect(try wheelOf(p, "n0d0").moved == 1)
        #expect(p.cols.filter(\.enters).map(\.text) == ["s"])
        #expect(!(p.cols.last?.replaces ?? true))
    }

    @Test("a new label shows whole and the same text changes nothing")
    func aNewLabelShowsWholeAndTheSameTextChangesNothing() {
        let labels = RollingTextLabels()
        let p = plan(labels, "whole", "12 files")
        #expect(p.cols.allSatisfy { !$0.enters })
        let again = plan(labels, "whole", "12 files")
        #expect(again.cols.allSatisfy { !$0.enters })
        #expect(p.cols.map(\.id) == again.cols.map(\.id))
    }

    @Test("a burst keeps the faces the reel may still be between")
    func aBurstKeepsTheFacesTheReelMayStillBeBetween() throws {
        let labels = RollingTextLabels()
        _ = plan(labels, "burst", "1")
        for n in ["2", "3", "4", "5", "14", "8"] {
            _ = plan(labels, "burst", n)
        }
        let w = try wheelOf(plan(labels, "burst", "8"), "n0d0")
        #expect(w.target == 8, "14 → 8 rolls down six faces, not up four")
        #expect(w.span().lo == 4 && w.span().hi == 15)
    }

    @Test("memory is bounded and a label built every frame keeps its own")
    func memoryIsBoundedAndALabelBuiltEveryFrameKeepsItsOwn() {
        let labels = RollingTextLabels()
        for i in 0..<3_000 {
            _ = plan(labels, "busy", "\(i % 7)")
            _ = plan(labels, "row-\(i)", "0:30")
            let stored = labels.stored
            #expect(stored.labels <= RollingTextMemory.maxLabels && stored.bytes <= RollingTextMemory.maxBytes)
        }
        let first = plan(labels, "busy", "3")
        let again = plan(labels, "busy", "3")
        #expect(again.cols[0].id == first.cols[0].id, "the busy label kept its memory")
    }

    @Test("long labels are bounded by bytes")
    func longLabelsAreBoundedByBytes() {
        let labels = RollingTextLabels()
        let long = String(repeating: "x", count: 2_000)
        for i in 0..<200 {
            _ = plan(labels, "long-\(i)", long)
            #expect(labels.stored.bytes <= RollingTextMemory.maxBytes)
        }
    }

    private func kept(_ old: String, _ new: String) -> String {
        let o = old.map { String($0) }
        let n = new.map { String($0) }
        return zip(RollingTextMemory.diff(old: o, new: n, trailing: false), n).map { $0 != nil ? $1 : "_" }.joined()
    }

    @Test("prose keeps its prefixes, suffixes and runs")
    func proseKeepsItsPrefixesSuffixesAndRuns() {
        #expect(kept("Copy password", "Copied, clears in 0:30") == "Cop___________________")
        #expect(kept("Save draft", "Saved draft") == "Save_ draft")
        #expect(kept("xxabyy", "xqqqabzyy") == "x___ab_yy")
        #expect(kept("e\u{301}x", "e\u{301}y") == "e\u{301}_")
    }

    @Test("replaced prose pairs within each changed run")
    func replacedProsePairsWithinEachChangedRun() {
        let m: [Int?] = [0, nil, nil, 2]
        #expect(RollingTextMemory.pairRuns(oldLen: 3, matched: m, trailing: false) == [nil, 1, nil, nil])
        #expect(RollingTextMemory.pairRuns(oldLen: 3, matched: m, trailing: true) == [nil, nil, 1, nil])
    }

    @Test("bidi text is one text")
    func bidiTextIsOneText() {
        #expect(RollingTextTokens.bidi("אב 12") && !RollingTextTokens.bidi("Used 12 tools"))
        let plain = RollingText<Int>(key: "bidi", value: "אב 12", store: RollingTextStore()).build()
        #expect(plain.children.isEmpty && plain.keyId == "bidi")
    }

    /// In a right-to-left window a count keeps its digits in reading order (12, not 21).
    @Test("digits keep their order in a right-to-left window")
    func digitsKeepTheirOrderInARightToLeftWindow() throws {
        let kit = Kit.neutral(dark: true)
        let store = RollingTextStore()
        let rt = Runtime(state: "12", viewport: Vec2(300, 100), pixelScale: 1.0, systemDark: true) { s, _ in
            col().dir(.rtl).w(300).child(RollingText<String>(key: "rtl-count", value: s, kit: kit, store: store).build())
        }
        _ = rt.frame(at: 0.0)
        let els = rt.elements()
        let top = try #require(els.first { $0.key == "rtl-count" }).rect[1]
        // Each wheel's face at rest sits level with the label; the rest of its reel is clipped away.
        let cells = els
            .filter { e in
                guard let k = e.key else { return false }
                return k.hasPrefix("rtl-count.") && k.contains(".t.") && abs(e.rect[1] - top) < 0.5
            }
            .map { ($0.text ?? "", $0.rect[0]) }
            .sorted { $0.1 < $1.1 }
        #expect(cells.map(\.0).joined() == "12")
    }
}
