/// The Unicode Extended_Pictographic property, shared with word breaking.
public func isPictographic(_ scalar: Unicode.Scalar) -> Bool {
    ImeWordBreak.properties(of: scalar).pictographic
}

/// Emoji routing is decided for the entire extended grapheme. A text
/// presentation selector wins over modifiers, joiners and emoji defaults.
func isEmojiCluster(_ cluster: Character) -> Bool {
    let scalars = cluster.unicodeScalars
    if scalars.contains("\u{FE0E}") { return false }
    if scalars.first?.properties.isEmojiPresentation == true { return true }
    return scalars.contains {
        switch $0.value {
        case 0xFE0F, 0x20E3, 0x1F3FB...0x1F3FF, 0x1F1E6...0x1F1FF, 0xE0020...0xE007F: true
        default: false
        }
    }
}

struct TextFallbackRange: Equatable {
    enum Route { case emoji, keyboard, math }
    var range: Range<Int>
    let route: Route

    /// Only graphemes containing a non-ASCII byte can match a special face.
    /// Leave one ASCII byte of context on both sides for selectors, keycaps
    /// and Unicode Prepend. Two adjacent ASCII bytes reset lookbehind.
    static func collect(_ text: String, into result: inout [Self]) {
        result.removeAll(keepingCapacity: true)

        func push(_ range: Range<Int>, _ route: Route) {
            if let last = result.indices.last, result[last].route == route,
               result[last].range.upperBound == range.lowerBound {
                result[last].range = result[last].range.lowerBound..<range.upperBound
            } else {
                result.append(Self(range: range, route: route))
            }
        }

        func visit(_ chunk: Substring, at origin: Int) {
            var byte = origin
            for grapheme in chunk {
                let end = byte + grapheme.utf8.count
                defer { byte = end }
                if grapheme.isASCII { continue }
                if isEmojiCluster(grapheme) {
                    push(byte..<end, .emoji)
                } else if grapheme.unicodeScalars.contains(where: isKeyboardSymbol) {
                    push(byte..<end, .keyboard)
                } else {
                    var offset = byte
                    for scalar in grapheme.unicodeScalars {
                        let next = offset + scalar.utf8.count
                        if UnicodeScripts.isMathSymbol(scalar) { push(offset..<next, .math) }
                        offset = next
                    }
                }
            }
        }

        let read = text.utf8.withContiguousStorageIfAvailable { utf8 in
            let bytes = UnsafeRawBufferPointer(utf8)
            func nonASCII(from start: Int) -> Int {
                var i = start
                while bytes.count - i >= 8 {
                    let block = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self))
                    let high = block & 0x8080_8080_8080_8080
                    if high != 0 { return i + high.trailingZeroBitCount / 8 }
                    i += 8
                }
                while i < bytes.count && bytes[i] < 128 { i += 1 }
                return i
            }

            var found = nonASCII(from: 0)
            while found < bytes.count {
                let start = max(0, found - 1)
                var cursor = found
                while cursor < bytes.count {
                    if bytes[cursor] < 128, cursor + 1 < bytes.count, bytes[cursor + 1] < 128 {
                        cursor += 1
                        break
                    }
                    cursor += 1
                }
                let lo = text.utf8.index(text.startIndex, offsetBy: start)
                let hi = text.utf8.index(lo, offsetBy: cursor - start)
                visit(text[lo..<hi], at: start)
                found = nonASCII(from: cursor)
            }
            return true
        }
        if read == nil { visit(text[...], at: 0) }
    }

    static func ranges(_ route: Route, in text: String) -> [Range<Int>] {
        var result: [Self] = []
        collect(text, into: &result)
        return result.compactMap { $0.route == route ? $0.range : nil }
    }
}

func emojiRanges(_ text: String) -> [Range<Int>] {
    TextFallbackRange.ranges(.emoji, in: text)
}
