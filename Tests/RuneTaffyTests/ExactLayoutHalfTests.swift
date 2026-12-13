import Testing
@testable import RuneTaffy

@Suite("Lossless binary16 layout storage")
struct ExactLayoutHalfTests {
    @Test func everyNormalEncodingRoundTrips() {
        for sign: UInt32 in [0, 0x8000_0000] {
            #expect(ExactLayoutHalf(Float(bitPattern: sign))?.value.bitPattern == sign)
            for magnitude: UInt32 in 0x0400...0x7BFF {
                let pattern = sign | ((magnitude << 13) + (112 << 23))
                let packed = ExactLayoutHalf(Float(bitPattern: pattern))
                guard packed?.value.bitPattern == pattern,
                      packed?.bits == UInt16(magnitude | (sign >> 16)) else {
                    Issue.record("normal encoding failed at \(pattern)")
                    return
                }
            }
        }
        for n in 0...2048 {
            let f = Float(n)
            var style = CompactStyle.runeBase()
            style.setMinWidth(.length(f))
            style.setMaxHeight(.length(f * 0.5))
            style.setPadLeft(f * 0.25)
            if style.storageTier != .inline || style.minSize.width != .length(f) ||
                style.maxSize.height != .length(f * 0.5) || style.inlinePaddingValues.left != f * 0.25 {
                Issue.record("integer, half or quarter pixel failed at \(n)")
                return
            }
        }
    }

    @Test func allOtherValuesSpillWithoutRounding() {
        let values: [Float] = [2049, 65536, 100_000, 0.1, 0.333333, 12.345, 1e-6,
                               .infinity, -.infinity, Float(bitPattern: 0x7FC0_1EB4), .leastNonzeroMagnitude]
        for value in values {
            #expect(ExactLayoutHalf(value) == nil)
            var style = CompactStyle.runeBase()
            style.setPadLeft(value)
            style.setPadTop(-0.0)
            #expect(style.storageTier == .boxModel)
            #expect(style.inlinePaddingValues.left.bitPattern == value.bitPattern)
            #expect(style.inlinePaddingValues.top.bitPattern == Float(-0.0).bitPattern)
            style.gap = Size(width: .percent(value), height: .length(-0.0))
            style.flexGrow = value
            style.flexShrink = value
            style.setMinWidth(.length(value))
            style.setMaxHeight(.percent(value))
            #expect(style.storageTier == .full)
            guard case .length(let minWidth) = style.minSize.width,
                  case .percent(let maxHeight) = style.maxSize.height,
                  case .percent(let gap) = style.gap.width else {
                Issue.record("spilled values lost their units")
                continue
            }
            for restored in [minWidth, maxHeight, gap, style.flexGrow, style.flexShrink] {
                #expect(restored.bitPattern == value.bitPattern)
            }
            let copy = style
            style.setMinWidth(.length(2048))
            style.setMaxHeight(.auto)
            #expect(style.storageTier == .boxModel)
            style.gap = Size(width: .zero, height: .zero)
            style.flexGrow = 1
            style.flexShrink = 1
            style.setPadLeft(12)
            #expect(style.heapBytes() == 0)
            #expect(copy.inlinePaddingValues.left.bitPattern == value.bitPattern)
            #expect(style.inlinePaddingValues.top.bitPattern == Float(-0.0).bitPattern)
        }
    }

    @Test func fullColumnsAndLargeVirtualInsetsRemainCompact() {
        var style = CompactStyle.runeBase()
        style.setGridColumnFull()
        #expect(style.gridColumn == Line(start: .line(1), end: .line(-1)))
        #expect(style.gridRow == Line(start: .auto, end: .auto))
        style.setPadLeft(8)
        style.setPadTop(70_000.5)
        style.setPadBottom(12.345)
        #expect(style.storageTier == .boxModel)
        #expect(style.inlinePaddingValues == Rect(left: 8, right: 0, top: 70_000.5, bottom: 12.345))
        style.padding.right = .percent(0.125)
        #expect(style.resolvedPadding(parentWidth: 80) == Rect(left: 8, right: 10, top: 70_000.5, bottom: 12.345))
        style.gridColumn = Line(start: .auto, end: .auto)
        style.setPadTop(4)
        style.setPadBottom(8)
        #expect(style.storageTier == .inline)
        #expect(style.padding.right == .percent(0.125))
    }
}
