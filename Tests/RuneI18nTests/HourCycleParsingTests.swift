import Testing
import RuneI18n

@Suite("Clock conventions and locale fallback", .serialized)
struct HourCycleParsingTests {
    @Test func platformFieldLettersIgnoreQuotedLiteralsAndEscapedQuotes() {
        #expect(HourCycle() == .h24)
        #expect(HourCycle.fromIs24Hour(true).is24Hour)
        #expect(HourCycle.fromIs24Hour(false).is12Hour)
        for format in ["HH:mm", "H:mm:ss", "HH'h'mm'm'", "'h' HH:mm"] {
            #expect(HourCycle.fromWindowsTimeFormat(format) == .h24)
        }
        for format in ["h:mm a", "hh:mm tt", "h:mm:ss tt", "'H' h:mm", "'Hour' h:mm tt", "'' 'H' h:mm", "'It''s H' h:mm"] {
            #expect(HourCycle.fromWindowsTimeFormat(format) == .h12)
        }
        for format in ["", "mm:ss", "k:mm", "K:mm", "'HH'"] {
            #expect(HourCycle.fromWindowsTimeFormat(format) == nil)
        }
        for format in ["HH", "H", "k", "HH 'ч.'", "'h' k"] {
            #expect(HourCycle.fromAppleFormatTemplate(format) == .h24)
        }
        for format in ["h a", "K a", "'H' h a", "'k' K a"] {
            #expect(HourCycle.fromAppleFormatTemplate(format) == .h12)
        }
        #expect(HourCycle.fromAppleFormatTemplate("") == nil)
    }

    @Test func browserAndGnomePreferencesAreDistinctProtocols() {
        for raw in ["h23", "h24", " H23 "] { #expect(HourCycle.fromIntlHourCycle(raw) == .h24) }
        for raw in ["h11", "h12", "H12"] { #expect(HourCycle.fromIntlHourCycle(raw) == .h12) }
        for raw in ["", "24h", "12h"] { #expect(HourCycle.fromIntlHourCycle(raw) == nil) }
        #expect(HourCycle.fromIntlHour12(false) == .h24)
        #expect(HourCycle.fromIntlHour12(true) == .h12)
        #expect(HourCycle.fromGnomeClockFormat(" 24H ") == .h24)
        #expect(HourCycle.fromGnomeClockFormat("12h") == .h12)
        #expect(HourCycle.fromGnomeClockFormat("h12") == nil)
        #expect(HourCycle.fromGnomeClockFormat("") == nil)
    }

    @Test func localeHourExtensionOverridesRegionAndEnvironmentUsesTimePrecedence() {
        for tag in ["en_US.UTF-8", "en-AU", "en-CA", "de-DE-u-hc-h12", "de-Latn-DE-u-ca-gregory-hc-h11"] {
            #expect(HourCycle.fromLocaleTag(tag) == .h12, "\(tag)")
        }
        for tag in ["fr-CA", "en_GB.UTF-8", "de_DE.UTF-8@euro", "ja-JP", "en-US-u-hc-h23", "en", "fr-Latn-CA"] {
            #expect(HourCycle.fromLocaleTag(tag) == .h24, "\(tag)")
        }
        for tag in ["C", "C.UTF-8", "POSIX", ""] { #expect(HourCycle.fromLocaleTag(tag) == nil) }
        var settings = ["LC_ALL": "de_DE.UTF-8", "LC_TIME": "en_US.UTF-8", "LANG": "de_DE.UTF-8"]
        #expect(HourCycle.fromPOSIXEnv { settings[$0] } == .h24)
        settings["LC_ALL"] = "  "
        #expect(HourCycle.fromPOSIXEnv { settings[$0] } == .h12)
        settings["LC_TIME"] = "C.UTF-8"
        #expect(HourCycle.fromPOSIXEnv { settings[$0] } == nil)
        settings["LC_TIME"] = "POSIX"
        #expect(HourCycle.fromPOSIXEnv { settings[$0] } == nil)
    }

    @Test func androidPreferenceIsSharedAcrossReads() async {
        let prior = HourCycle.androidHourCycle
        defer {
            if let prior { HourCycle.setAndroidHourCycle(prior) } else { HourCycle.clearAndroidHourCycle() }
        }
        HourCycle.clearAndroidHourCycle()
        #expect(HourCycle.androidHourCycle == nil)
        #expect(HourCycle.setAndroidIs24Hour(false) == .h12)
        let read = await Task.detached { HourCycle.androidHourCycle }.value
        #expect(read == .h12)
        #expect(HourCycle.setAndroidIs24Hour(true) == .h24)
        #expect(HourCycle.androidHourCycle == .h24)
    }
}
