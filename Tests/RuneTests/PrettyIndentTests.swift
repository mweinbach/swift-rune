import Foundation
import Testing
@testable import Rune

@MainActor
@Suite struct PrettyIndentTests {
    @Test func breakScoringUsesDistinctFirstAndContinuationWidths() {
        func wrap(_ width: Float, first: Float, pretty: Bool) -> [String] {
            PrettyLineBreaker.wrap("into the end of today and a day", width: width - first,
                                   fontSize: 14, wrapAnywhere: false, pretty: pretty,
                                   firstIndent: first, continuationIndent: 35) { _, _ in
                (7, 0, 0)
            }.map(\.text)
        }
        #expect(wrap(112, first: 0, pretty: false) == ["into the end of ", "today and a ", "day"])
        #expect(wrap(112, first: 0, pretty: true) == ["into the end of ", "today and ", "a day"])
        #expect(wrap(133, first: 24, pretty: false) == ["into the end of ", "today and a ", "day"])
        #expect(wrap(133, first: 24, pretty: true) == ["into the end ", "of today and ", "a day"])
    }

    @Test func alignedProseKeepsMeasuredHangingIndents() {
        let system = TextSystem()
        let prose = "10:42 Ada: A short prose paragraph designed to end with a lone word."
        for (hang, align) in [(HangingIndent.points(36), TextAlign.leading), (.points(36), .center),
                              (.points(36), .trailing), (.chars(11), .leading)] {
            var style = TextStyle(size: 14, lineHeight: 20, align: align, wrap: .wrap)
            style.pretty = true
            style.hangingIndent = hang
            let shaped = system.shape(text: prose, style: style, maxWidth: 210, pixelScale: 2)
            let lines = system.visualLines(in: shaped)
            #expect(lines.count >= 2)
            for (index, line) in lines.enumerated() {
                var end = line.utf8End
                while end > line.utf8Start && prose.utf8[prose.utf8.index(prose.utf8.startIndex, offsetBy: end - 1)] == 0x20 {
                    end -= 1
                }
                let edge = system.caretRect(in: shaped, utf8Offset: end, upstream: true, pixelScale: 2)
                #expect(edge.x <= 211.5)
                if index != 0 && align == .leading { #expect(line.originX > 20) }
            }
        }
    }

    @Test func noWrapRetainsScalarSeamsInsideExtendedGraphemes() {
        let text = "e\u{301}x 42"
        #expect(InlineIconLayout.isUTF8Boundary(1, in: text))
        #expect(!InlineIconLayout.isUTF8Boundary(2, in: text))
        #expect(InlineIconLayout.snapUTF8Boundary(2, in: text) == 1)
        #expect(InlineIconLayout.wordByteLength(startingAt: 1, in: text) == 3)
        #expect(TextNoWrap.sanitize([1..<3, 2..<7, 3..<6], in: text) == [1..<3, 3..<6])
    }

    @Test func softBreaksHonorRangeAndNoWrapBoundaries() {
        let phrase = "prefix alpha beta gamma suffix" as NSString
        let breaks = PrettyLineBreaker.lineBreakOpportunities(in: phrase, from: 7, to: 23)
        #expect(breaks == [13, 18])
        #expect(breaks.filter { !TextNoWrap.isBreakSuppressed(at: $0, in: [7..<18]) } == [18])
    }

    #if canImport(_FoundationICU) || canImport(Darwin)
    @Test func repeatedDictionarySegmentationKeepsScalarBoundaries() {
        let samples = [
            "ภาษาไทยเป็นภาษาประจำชาติของประเทศไทย",
            "ພາສາລາວເປັນພາສາທາງການຂອງປະເທດລາວ",
            "ភាសាខ្មែរជាភាសាផ្លូវការរបស់ប្រទេសកម្ពុជា",
            "မြန်မာဘာသာစကားသည်မြန်မာနိုင်ငံ၏ရုံးသုံးဘာသာစကားဖြစ်သည်",
        ]
        func breaks(_ sample: String) -> [Int] {
            PrettyLineBreaker.lineBreakOpportunities(in: sample as NSString, from: 0, to: sample.utf16.count)
        }
        let reference = samples.map(breaks)
        for _ in 0..<3 {
            for (sample, expected) in zip(samples, reference) {
                let found = breaks(sample)
                #expect(!found.isEmpty)
                #expect(found == expected)
                #expect(found == Array(Set(found)).sorted())
                for i in found {
                    #expect(i > 0 && i < sample.utf16.count)
                    let index = sample.utf16.index(sample.utf16.startIndex, offsetBy: i)
                    #expect(index.samePosition(in: sample.unicodeScalars) != nil)
                }
            }
        }
    }
    #endif
}
