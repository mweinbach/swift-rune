import Testing
@testable import Rune

@Suite("Logical font sizes and variation precedence")
struct OpticalSizeTests {
    @Test func automaticSizingAllowsAuthoredAxesAndFixedSizingOverridesThem() {
        #expect(OpticalSize.auto.points(for: 13, hasExplicitAxis: false) == 13)
        #expect(OpticalSize.auto.points(for: 13, hasExplicitAxis: true) == nil)
        #expect(OpticalSize.fontDefault.points(for: 13, hasExplicitAxis: false) == nil)
        #expect(OpticalSize.fixed(17).points(for: 13, hasExplicitAxis: true) == 17)
        for size in [Float.nan, .infinity, 0, -1] {
            #expect(OpticalSize.fixed(size).points(for: 13, hasExplicitAxis: false) == nil)
            #expect(OpticalSize.auto.points(for: size, hasExplicitAxis: false) == nil)
        }
    }

    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    private func axes(_ style: TextStyle, _ scale: Float, span: TextSpan? = nil) -> [Float] {
        let font = DesktopFont(style: style, span: span, families: ("Inter", "IBM Plex Mono"),
                               language: nil, scale: scale)
        return font.variations.split(separator: ",").compactMap { setting in
            setting.hasPrefix("opsz=") ? Float(setting.dropFirst(5)) : nil
        }
    }

    @Test func automaticAxisAndCacheKeySeparateLogicalAndPhysicalSize() {
        let small = TextStyle(size: 13, weight: 440)
        let large = TextStyle(size: 26, weight: 440)
        // All three requests rasterize at 26 pixels.
        #expect(axes(small, 2) == [13])
        #expect(axes(large, 1) == [26])
        #expect(axes(large, 2, span: TextSpan("span", size: 13)) == [13])
        #expect(axes(small, 2) == [13])
        #expect(axes(small.opticalSizing(.fontDefault), 2).isEmpty)
    }

    @Test func fontVariationListOwnsAutomaticButNotFixedSize() {
        let styled = TextStyle(size: 13).variations("'wght' 450, 'opsz' 22")
        #expect(axes(styled, 2) == [22])
        #expect(axes(styled.opticalSizing(.fixed(17)), 2) == [17])
        #expect(axes(styled.opticalSizing(.fixed(-1)), 2).isEmpty)
        #expect(axes(styled.opticalSizing(.fontDefault), 2) == [22])
    }
    #endif
}
