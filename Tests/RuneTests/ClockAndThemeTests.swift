import Foundation
import Testing
@testable import Rune

@Suite("Clock arithmetic and theme token lookup")
struct ClockAndThemeTests {
    @Test func instantChecksAndSaturatingDurations() {
        let a = RuneInstant(.milliseconds(1000))
        let b = a + .milliseconds(250)
        #expect(b - a == .milliseconds(250))
        #expect(a - b == .zero)
        #expect(a.checkedDurationSince(b) == nil)
        #expect(b.checkedDurationSince(a) == .milliseconds(250))
        #expect(b.checkedSub(.milliseconds(250)) == a)
        #expect(a.checkedSub(.seconds(2)) == nil)
        #expect(a.checkedAdd(.seconds(Int64.max)) == nil)
        #expect(a.checkedAdd(.milliseconds(250)) == b)
        var c = a
        c += .milliseconds(5)
        c -= .milliseconds(5)
        #expect(c == a && a < b)
        #expect(RuneTime.now().elapsed() >= .zero)
        #expect(abs(RuneTime.systemNow().timeIntervalSinceNow) < 60)
        #expect(RuneTime.unixEpoch.timeIntervalSince1970 == 0)
        #expect(RunePageClock.pageAge(milliseconds: .greatestFiniteMagnitude) == nil)
        #expect(RunePageClock.pageAge(milliseconds: .nan) == nil)
        #expect(RunePageClock.pageAge(milliseconds: 3500.0) == 3.5)
        #if !(os(WASI) && RUNE_BROWSER_TEXT)
        #expect(RunePageClock.pageAge() == nil)
        #endif
    }

    @Test func epochConversionUsesFloorBeforeTheEpoch() {
        let instant = LocalTime.atOffset(epochMs: -1, offset: 0)
        #expect(instant == LocalTime(year: 1969, month: 12, day: 31, hour: 23, minute: 59, second: 59, offset: 0))
        let half = LocalTime.atOffset(epochMs: -1, offset: 19_800)
        #expect(half.year == 1970 && half.hour == 5 && half.minute == 29 && half.second == 59)
        #expect(LocalTime.atOffset(epochMs: .min, offset: .min).year < 0)
        #expect(LocalTime.atOffset(epochMs: .max, offset: .max).year > 1970)
    }

    @Test func tokensKeepZeroAndOneAndOrderDiagnosticSuggestions() throws {
        let json = #"""
        {"numbers":{"one":1,"zero":0,"fraction":0.5,"enabled":true,"disabled":false},
         "palette":{"name":"#ffffff","extra":"#eeeeee","bg":"#f00"},
         "light":{"name":"#888888","bg":"#111111","z-edge":"#ffffff","d-edge":"#fff",
                  "c-edge":"#fff","b-edge":"#fff","a-edge":"#fff","e-edge":"#fff","f-edge":"#fff"}}
        """#
        let t = try JsonTheme.fromJSON(json, dark: false)
        #expect(t.name == "theme")
        #expect(try t.requiredNumber("one") == 1)
        #expect(try t.requiredNumber("zero") == 0)
        #expect(try t.requiredNumber("fraction") == 0.5)
        #expect(t.num("enabled") == nil && t.num("disabled") == nil)
        #expect(t.tryColor("name") == Color.hex("#888888"))
        #expect(try t.requiredColor("bg") == Color.hex("#111111"))
        #expect(t.tryColor("extra") == Color.hex("#eeeeee"))
        #expect(t.color("missing") == .transparent)
        #expect(throws: ThemeLookupError.color(theme: "theme", key: "panel-edge",
            similar: ["a-edge", "b-edge", "c-edge", "d-edge", "e-edge", "f-edge"])) {
            try t.requiredColor("panel-edge")
        }
        #expect(throws: ThemeLookupError.number(theme: "theme", key: "missing")) {
            try t.requiredNumber("missing")
        }
    }

    @Test func trackingAndNamedFamiliesUseTheExistingShapeKey() {
        let base = TextStyle(size: 18, weight: 400)
        let f: Family = .named("abc, def")
        let a = base.family(f).tracking(1.25).opticalSize(13).italic()
        #expect(a == base.family(.custom("abc, def")).letterSpacing(1.25).opticalSizing(.fixed(13)).italic())
        #expect(base.family(.mono) == base.mono())
        #expect(base.family(.sans) == base)
        #expect(a.linePx() == 22.5)
        #expect(a.tracking == 1.25)
        #expect(base.tracking(-0.0).hashValue == base.tracking(0.0).hashValue)
    }
}
