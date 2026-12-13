import Testing
@testable import Rune

@Suite("Compact immutable label storage", .serialized)
struct TextOwnershipTests {
    @Test func inlineBoundaryAndRawUTF8Equality() throws {
        #expect(MemoryLayout<TextStr>.stride <= 3 * MemoryLayout<Int>.stride)
        #expect(MemoryLayout<TextStr?>.stride <= 3 * MemoryLayout<Int>.stride)
        let limit = TextStr.inlineCapacity
        for atLimit in [String(repeating: "x", count: limit), String(repeating: "á", count: limit / 2)] {
            let short = TextStr(atLimit)
            #expect(short.utf8Count == limit)
            #expect(short.isInline && short.capacity == 0 && short.heapBytes == 0)
            #expect(short.asStr == atLimit)
            let next = TextStr(atLimit + "x")
            #expect(!next.isInline && next.capacity == limit + 1 && next.heapBytes == limit + 1)
        }
        let first = TextStr("é")
        #expect(first == "é")
        #expect("é" == first)
        let second = TextStr("e\u{301}")
        #expect(first != second)
        #expect(first > second)
        #expect(TextStr("x\0y").utf8Count == 3)
        let value: TextStr = "word"
        let handle = SharedText("word")
        let held = TextStr.fromShared(handle)
        #expect(value.isStatic && held.asShared === handle)
        #expect(Set([value, held, TextStr("word"), .native("word")]).count == 1)
        var seen = Set<ObjectIdentifier>()
        #expect(held.retainedBytes(seen: &seen) == 2 * MemoryLayout<UInt>.size + 4)
        #expect(TextStr.fromShared(handle).retainedBytes(seen: &seen) == 0)
        #expect(TextStr.fromShared(SharedText("")).isStatic)
        #expect(TextStr.fromStatic("🙂").asStr == "🙂")
    }

    @Test func secureLabelMaterializesImmutableDedicatedBytesAndRedactsDescriptions() {
        for value in [TextStr.fromStatic("secret"), TextStr("π🤐"), TextStr.fromShared(SharedText("shared")),
                      TextStr(String(repeating: "secret-", count: 20))] {
            var hidden = value
            hidden.materializeOwned()
            #expect(hidden.isSecureStorage && !hidden.isInline && !hidden.isShared)
            #expect(hidden.capacity == value.utf8Count)
            #expect(hidden.asStr == value.asStr)
            #expect(String(describing: hidden) == "<redacted>")
            #expect(String(reflecting: hidden) == "<redacted>")
            let snapshot = hidden
            hidden.clear()
            #expect(hidden.isEmpty && hidden.isStatic)
            #expect(snapshot == value && !value.isSecureStorage)
        }
    }

    @Test func fourProbeWeakPoolPreservesValuesAndAuthorshipAcrossCollisions() throws {
        #expect(MemoryLayout<TextStyleRef>.stride == MemoryLayout<UInt>.stride)
        let base = TextStyleRef(TextStyle())
        #expect(base.identity == nil)
        #expect(base.sharesStorage(with: TextStyleRef()))
        var colliding = [TextStyle]()
        for i in 0..<20 {
            let item = TextStyle(size: 17, weight: 550, family: .custom("demo-\(100+i)"))
            if colliding.isEmpty || TextStyleRef.slot(for: item) == TextStyleRef.slot(for: colliding[0]) {
                colliding.append(item)
            }
            if colliding.count == 4 { break }
        }
        try #require(colliding.count == 4)
        let held = colliding.map(TextStyleRef.init)
        for _ in 0..<8 {
            for (i, style) in colliding.enumerated() {
                let again = TextStyleRef(style)
                #expect(again.sharesStorage(with: held[i]))
                #expect(again.value.family == colliding[i].family)
            }
        }
        let explicit = TextStyleRef(TextStyle(align: .leading, wrap: .noWrap))
        #expect(explicit.value.suppliesAlignment && explicit.value.suppliesWrap)
        #expect(!base.value.suppliesAlignment && !base.value.suppliesWrap)
        let zero = TextStyleRef(TextStyle(letterSpacing: -0.0, opticalSize: .fixed(-0.0)))
        #expect(zero.value.letterSpacing.bitPattern == Float(-0.0).bitPattern)
        let styleA = TextStyleRef(TextStyle(family: .custom("café"), variations: "é"))
        let styleB = TextStyleRef(TextStyle(family: .custom("cafe\u{301}"), variations: "e\u{301}"))
        #expect(!styleA.sharesStorage(with: styleB))
        #expect(styleA.value.variations.utf8.count == 2)
        #expect(styleB.value.variations.utf8.count == 3)
    }

    @Test func weakPoolDoesNotPinTransientSizes() {
        let style = TextStyle(size: 24.5, family: .monospace)
        let pair = [TextStyleRef(style), TextStyleRef(style)]
        #expect(pair[0].sharesStorage(with: pair[1]))
        for step in 1...300 {
            let dynamic = TextStyleRef(TextStyle(size: Float(step) / 2 + 7))
            #expect(dynamic.value.size == Float(step) / 2 + 7)
        }
        #expect(pair[0].value == style && pair[1].value == style)
    }
}
