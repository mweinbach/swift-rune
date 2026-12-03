import Testing
@testable import Rune

/// Guards the inline size of `TextStyle` (stored in every `El`): deep debug view builders keep many
/// `El` temporaries per stack frame, so growth here overflows 512 KB cooperative test threads.
@Suite("Sync3355 graphics: TextStyle stays small")
struct Sync3355GraphicsTextStyleSizeTests {
    @Test("TextStyle and El strides stay at or below their pre-sync sizes")
    func textStyleStride() {
        let style = MemoryLayout<TextStyle>.stride
        let el = MemoryLayout<El<()>>.stride
        print("TextStyle stride \(style), El stride \(el)")
        // f9e32c05 (pre-sync): TextStyle 152, El 608.
        #expect(style <= 152, "TextStyle is \(style) bytes")
        #expect(el <= 608, "El is \(el) bytes")
    }

    @Test("Boxed rare fields keep value semantics, equality and hashing")
    func boxedFieldsValueSemantics() {
        var a = TextStyle.body
        let b = a
        a.hangingIndent = .points(12)
        #expect(a != b)
        #expect(b.hangingIndent == .none)
        a.hangingIndent = .none
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        a.spanStyles = []
        a.noWrapRanges = [0..<3]
        var c = a
        c.noWrapRanges.append(4..<6)
        #expect(a.noWrapRanges == [0..<3])
        #expect(c.noWrapRanges == [0..<3, 4..<6])
        #expect(a.byteOrder(true).isByteOrder)
    }
}
