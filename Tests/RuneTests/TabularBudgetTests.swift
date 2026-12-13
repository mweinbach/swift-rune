import Testing
@testable import Rune

@Suite("Live tabular templates")
struct TabularBudgetTests {
    @Test func currentMaskUpdatesOnlyOnMatchingLiterals() throws {
        let system = TextSystem()
        let style = TextStyle(size: 14).mono().tabularNums()
        var slot: TabularGlyphs?
        let initial = system.layoutLiveTabularInto("00:04", style: style, scale: 1, slot: &slot)
        #expect(slot == nil)
        #expect(system.tabularTemplateCount == 1)
        #expect(system.tabularTemplateBytes == system.tabularCache.gaugeBytes)
        _ = system.layoutLiveTabularInto("00:04", style: style, scale: 1, slot: &slot)
        #expect(slot == nil)
        let next = system.layoutLiveTabularInto("02:15", style: style, scale: 1, slot: &slot)
        #expect(next.size == initial.size)
        var saved = try #require(slot)
        #expect(saved.digits == [0, 2, 1, 5])
        let oldID = saved.valueID
        let wrongLiteral = saved.updateIfSameTemplate(saved.template, text: "03.14")
        let wrongDigit = saved.updateIfSameTemplate(saved.template, text: "XX:15")
        #expect(!wrongLiteral && !wrongDigit)
        #expect(saved.valueID == oldID && saved.digits == [0, 2, 1, 5])
        let stable = system.layoutLiveTabularInto("08:57", style: style, scale: 1, slot: &slot)
        #expect(stable.size == initial.size)
        #expect(slot?.template === saved.template)
        #expect(slot?.valueID != oldID && slot?.digits == [0, 8, 5, 7])
        #expect(saved.digits == [0, 2, 1, 5])
        _ = system.layoutLiveTabularInto("offline", style: style, scale: 1, slot: &slot)
        #expect(slot == nil)
        #expect(system.tabularTemplateBytes == system.tabularCache.gaugeBytes)
        system.setLanguage("fr")
        #expect(system.tabularTemplateCount == 0)
        #expect(system.tabularCache.gaugeBytes == 0)
    }

    @Test func observationsAreBoundedAndHiddenWindowsReleaseEvenReservedStorage() {
        let system = TextSystem()
        let cache = system.tabularCache
        for index in 0..<(TabularCache.maxTabularTemplates + 25) {
            let style = TextStyle(size: 12 + Float(index) / 10).mono().tabularNums()
            let first = system.layoutLiveTabular("test0", style: style, scale: 1)
            #expect(first.glyphs == nil)
            #expect(system.tabularTemplateCount <= TabularCache.maxTabularTemplates)
            #expect(system.tabularTemplateBytes <= TabularCache.maxTabularBytes)
            #expect(system.tabularTemplateBytes == cache.gaugeBytes)
        }
        #expect(cache.count == TabularCache.maxTabularTemplates)
        #expect(cache.capacity > 0 && cache.bytes > 0)
        system.clearLayoutCaches()
        #expect(cache.count == 0 && cache.bytes == 0)
        #expect(cache.gaugeBytes == 0 && cache.capacity > 0)
        _ = system.layoutLiveTabular("44", style: TextStyle(size: 16).mono(), scale: 1)
        #expect(cache.count == 1)
        system.releaseHidden()
        #expect(cache.count == 0 && cache.bytes == 0)
        #expect(cache.capacity == 0 && cache.gaugeBytes == 0)
    }
}
