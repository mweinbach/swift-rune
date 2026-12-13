import Testing
@testable import Rune

@Suite("Fractional layout bounds and flex basis")
struct FractionalFlexBasisTests {
    private func rect(_ rt: Runtime<Void>, _ key: String) throws -> [Float] {
        let box = try #require(rt.element(byKey: key)).rect
        return [box[0], box[1], box[2], box[3]]
    }

    @Test func boundsResolveAgainstEachContainingBlockAfterResize() throws {
        let rt = Runtime(state: (), viewport: Vec2(400, 400), pixelScale: 1) { _, _ in
            var minWidth: El<Void> = el().key("setMinW").size(50, 20)
            var maxWidth: El<Void> = el().key("setMaxW").size(500, 20)
            var minHeight: El<Void> = el().key("setMinH").size(20, 30)
            var maxHeight: El<Void> = el().key("setMaxH").size(20, 250)
            minWidth.setMinWFrac(0.25)
            maxWidth.setMaxWFrac(0.5)
            minHeight.setMinHFrac(0.2)
            maxHeight.setMaxHFrac(0.25)
            return col().sizeFull().children([
                el().key("minW").size(50, 20).minWFrac(0.25), minWidth,
                el().key("maxW").size(500, 20).maxWFrac(0.8), maxWidth,
                el().key("minH").size(20, 30).minHFrac(0.2), minHeight,
                el().key("maxH").size(20, 250).maxHFrac(0.25), maxHeight
            ])
        }
        for (step, size) in [Vec2(400, 400), Vec2(600, 200), Vec2(100, 1200),
                             Vec2(250, 200), Vec2(800, 200)].enumerated() {
            rt.setViewport(size)
            _ = rt.frame(at: Double(step) / 60)
            for key in ["minW", "setMinW"] {
                let w = try rect(rt, key)[2]
                #expect(abs(w - max(50, size.x * 0.25)) < 0.01)
            }
            let maxW = try rect(rt, "maxW")[2]
            let setMaxW = try rect(rt, "setMaxW")[2]
            #expect(abs(maxW - min(500, size.x * 0.8)) < 0.01)
            #expect(abs(setMaxW - min(500, size.x * 0.5)) < 0.01)
            for key in ["minH", "setMinH"] {
                let h = try rect(rt, key)[3]
                #expect(abs(h - max(30, size.y * 0.2)) < 0.01)
            }
            for key in ["maxH", "setMaxH"] {
                let h = try rect(rt, key)[3]
                #expect(abs(h - min(250, size.y * 0.25)) < 0.01)
            }
        }
    }

    @Test func shrinkingKeepsExplicitMinimumInEitherOrder() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 40), pixelScale: 1) { _, _ in
            row().w(200)
                .child(el().key("first").size(200, 20).minWFrac(0.4).shrink(1))
                .child(el().key("last").size(200, 20).shrink(1).minWFrac(0.4))
                .child(el().key("other").size(200, 20).shrink(1))
        }
        _ = rt.frame(at: 0)
        for (key, width) in [("first", Float(80)), ("last", 80), ("other", 40)] {
            let actual = try rect(rt, key)[2]
            #expect(abs(actual - width) < 0.01)
        }
    }

    @Test func fixedAndFractionalBasesWrapBeforeFreeSpaceIsShared() throws {
        let rt = Runtime(state: (), viewport: Vec2(412, 400), pixelScale: 1) { _, _ in
            var fixed: El<Void> = row().w(300).flexWrap()
            var halved: El<Void> = row().wFull().flexWrap()
            var gapped: El<Void> = row().wFull().gap(12).flexWrap()
            for i in 0..<4 {
                var pts: El<Void> = el().key("pt\(i)").h(30)
                var half: El<Void> = el().key("half\(i)").h(24)
                if i == 3 {
                    pts.setFlexBasis(140)
                    half.setFlexBasisFrac(0.5)
                } else {
                    pts = pts.flexBasis(140)
                    half = half.flexBasisFrac(0.5)
                }
                fixed = fixed.child(pts)
                halved = halved.child(half)
                gapped = gapped.child(el().key("gap\(i)").h(30).grow(1).flexBasisFrac(0.45))
            }
            return col().sizeFull().children([fixed, halved, gapped])
        }
        for (step, width) in [Float(412), 612].enumerated() {
            rt.setViewport(Vec2(width, 400))
            _ = rt.frame(at: Double(step) / 60)
            for (key, w, h, gap) in [("pt", Float(140), Float(30), Float(0)),
                                     ("half", width * 0.5, 24, 0), ("gap", (width - 12) * 0.5, 30, 12)] {
                let firstY = try rect(rt, key + "0")[1]
                for index in 0..<4 {
                    let r = try rect(rt, key + String(index))
                    #expect(abs(r[0] - Float(index % 2) * (w + gap)) < 0.01)
                    #expect(abs(r[1] - firstY - Float(index / 2) * (h + gap)) < 0.01)
                    #expect(abs(r[2] - w) < 0.01)
                }
            }
        }
    }

    @Test func invalidFractionsAndLengthsBecomePositiveZero() {
        for bad in [Float(-0.5), -0.0, .nan, .infinity, -.infinity] {
            let item: El<Void> = el().minWFrac(bad).maxWFrac(bad).minHFrac(bad).maxHFrac(bad)
            let style = item.layout
            for bound in [style.minWidth, style.maxWidth, style.minHeight, style.maxHeight,
                          item.flexBasisFrac(bad).layout.flexBasis] {
                guard case .fraction(let fraction) = bound else {
                    Issue.record("fractional dimension was lost")
                    continue
                }
                #expect(fraction.bitPattern == Float.zero.bitPattern)
            }
            #expect(item.flexBasis(bad).layout.flexBasis == .points(0))
            #expect(item.basis(bad).layout.flexBasis == .points(0))
        }
        let overflow: El<Void> = el().minWFrac(1.25).flexBasisFrac(1.5)
        #expect(overflow.layout.minWidth == .fraction(1.25))
        #expect(overflow.layout.flexBasis == .fraction(1.5))
    }
}
