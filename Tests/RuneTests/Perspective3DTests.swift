import Foundation
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("3D subtree projection and inverse hit testing", .serialized)
struct Perspective3DTests {
    private static let angle = Float.pi / 6
    private static let pivot = Vec2(200, 150)

    private static func rotateX(_ a: Float) -> [Float] {
        let c = cosf(a), s = sinf(a)
        return [1, 0, 0, 0, 0, c, s, 0, 0, -s, c, 0, 0, 0, 0, 1]
    }

    private static func cameraY(_ a: Float, distance d: Float) -> [Float] {
        let c = cosf(a), s = sinf(a)
        return [c, 0, -s, s/d, 0, 1, 0, 0, s, 0, c, -c/d, 0, 0, 0, 1]
    }

    private static func turn(_ element: El<Void>, scale: Float = 1) -> Turn {
        element.resolvedTurn(rotate: element.rotate, rotateX: element.rotateX, rotateY: element.rotateY,
                             pivot: Vec2(pivot.x * scale, pivot.y * scale), pixelsPerPoint: scale) ?? .identity
    }

    private static func projectX(_ u: Float, _ v: Float, angle: Float, radius: Float = 1000) -> Vec2 {
        let w = 1 - sinf(angle) * v / radius
        return Vec2(pivot.x + u/w, pivot.y + cosf(angle) * v/w)
    }

    private static func matches(_ a: Vec2, _ b: Vec2, epsilon: Float = 0.002) -> Bool {
        abs(a.x - b.x) < epsilon && abs(a.y - b.y) < epsilon
    }

    @Test func zeroInvalidAndIdentityAvoidColdStorage() {
        let plain: El<Void> = el()
        for bad in [Float.zero, -Float.zero, .nan, .infinity, -.infinity] {
            #expect(plain.rotateX(bad)._cold == nil)
            #expect(plain.rotate3D(1, 0, 0, bad)._cold == nil)
        }
        for axis in [SIMD3<Float>.zero, SIMD3<Float>(1e-20, 0, 0), SIMD3<Float>(.nan, 1, 0),
                     SIMD3<Float>(1, .infinity, 0), SIMD3<Float>(0, 0, -.infinity)] {
            #expect(plain.rotate3D(axis, radians: Self.angle)._cold == nil)
        }
        var matrix = SubtreeTransform3D.identity
        matrix[1] = -Float.zero
        #expect(plain.transform4x4(matrix)._cold == nil)
        matrix[12] = .nan
        #expect(plain.transform4x4(matrix)._cold == nil)
        #expect(plain.transform4x4([1, 2])._cold == nil)
        let both = plain.transform4x4(Self.rotateX(0.5)).rotate3D(1, 1, 0, 0.5)
        let clearedAxis = both.rotate3D(0, 0, 0, 0.5)
        #expect(clearedAxis.hasTransform3D)
        #expect(!clearedAxis.transform4x4(matrix).hasTransform3D)
        #expect(!clearedAxis.transform4x4(SubtreeTransform3D.identity).hasTransform3D)
        #expect(plain.rotateX(0.1).rotateX(.nan).rotateX == 0)
        #expect(MemoryLayout<RenderInstance>.stride == 128)
    }

    @Test func cardinalAndDiagonalAxes() throws {
        let plain: El<Void> = el()
        let rx = Self.turn(plain.rotateX(Self.angle))
        let ry = Self.turn(plain.rotateY(Self.angle))
        #expect(rx == Self.turn(plain.rotate3D(1, 0, 0, Self.angle)))
        #expect(rx == Self.turn(plain.rotate3D(7.5, 0, 0, Self.angle)))
        #expect(rx == Self.turn(plain.rotate3D(.greatestFiniteMagnitude, 0, 0, Self.angle)))
        #expect(ry == Self.turn(plain.rotate3D(0, 3, 0, Self.angle)))
        let rz = Self.turn(plain.rotate(.pi / 4))
        let r3z = Self.turn(plain.rotate3D(0, 0, 1, .pi / 4))
        #expect(r3z.isAffine)
        for p in [Self.pivot, Vec2(250, 190), Vec2(110, 105), Vec2(290, 195)] {
            #expect(Self.matches(rz.apply(p), r3z.apply(p)))
            #expect(Self.matches(rz.unturn(p), r3z.unturn(p)))
        }
        let diagonal = Self.turn(plain.rotate3D(1, 1, 0, Self.angle).perspective(800))
        let axisPoint = Vec2(150, 100)
        #expect(Self.matches(diagonal.apply(axisPoint), axisPoint))
        let near = diagonal.apply(Vec2(150, 200))
        let far = diagonal.apply(Vec2(250, 100))
        #expect(hypotf(near.x - 200, near.y - 150) > hypotf(far.x - 200, far.y - 150))
        #expect(Self.matches(try #require(diagonal.unturnPoint(near)), Vec2(150, 200)))
    }

    @Test func matrixIncludesPerspectiveOnlyOnceAndScalesTranslations() throws {
        let plain: El<Void> = el()
        let camera = Self.cameraY(Self.angle, distance: 800)
        var shifted = SubtreeTransform3D.identity
        shifted[12] = 10
        shifted[13] = -5
        shifted[14] = -40
        for k: Float in [1, 2] {
            let y = Self.turn(plain.rotateY(Self.angle).perspective(800), scale: k)
            let encoded = Self.turn(plain.transform4x4(camera), scale: k)
            let x = Self.turn(plain.rotateX(Self.angle).perspective(600), scale: k)
            let rigid = Self.turn(plain.transform4x4(Self.rotateX(Self.angle)).perspective(600), scale: k)
            // Compare translations in points. Float transform coefficients and the
            // native Double trigonometric path round at different stages, so also
            // verify both physical homographies independently without a tolerance.
            func projected(_ cosine: Double, _ projective: Double) -> [Float] {
                let px = Double(Self.pivot.x * k), py = Double(Self.pivot.y * k)
                let w = 1 - px * projective
                return [Float(cosine + px * projective), 0, Float(px * w - px * cosine),
                        Float(py * projective), 1, Float(py * w - py), Float(projective), 0, Float(w)]
            }
            #expect(encoded.homography == projected(Double(camera[0]), Double(camera[3]) / Double(k)))
            #expect(y.homography == projected(cos(Double(Self.angle)), sin(Double(Self.angle)) / (800 * Double(k))))
            for (index, pair) in zip(y.homography, encoded.homography).enumerated() {
                let scale = index == 2 || index == 5 ? k : 1
                #expect(abs(pair.0 - pair.1) / scale < 1e-5)
            }
            for (a, b) in zip(x.homography, rigid.homography) { #expect(abs(a - b) < 1e-5) }
            let center = Vec2(Self.pivot.x * k, Self.pivot.y * k)
            let moved = Self.turn(plain.transform4x4(shifted), scale: k)
            let target = Vec2(center.x + k * 10 / 1.04, center.y - k * 5 / 1.04)
            #expect(Self.matches(moved.apply(center), target))
            let composed = plain.scaleXY(1.2, 0.9).transform4x4(shifted)
                .rotate3D(1, 1, 0, 0.15).rotateX(0.25).rotateY(0.2).rotate(0.1).perspective(900)
            let m = Self.turn(composed, scale: k)
            #expect(!m.isAffine && !m.isSingular)
            let projected = try #require(m.projectedPoint(center))
            let local = try #require(m.unturnPoint(projected))
            #expect(Self.matches(local, center))
        }
    }

    @Test func perspectiveBoundsAndHitsMatchBothFramePaths() throws {
        for native in [false, true] {
            let rt = Runtime(state: (), viewport: Vec2(600, 300), pixelScale: 2) { _, _ in
                row().size(600, 300).itemsStart()
                    .child(el().size(100, 100))
                    .child(el().key("card").size(200, 100).offset(0, 100).bg(.white)
                        .rotateX(Self.angle).hit())
                    .child(el().key("sibling").size(50, 100).bg(.black))
            }
            if native {
                let frame = rt.renderFrame(at: 0)
                let layer = try #require(frame.instances.first(where: { $0.isPerspectiveLayer }))
                let p = try #require(layer.layerTransform?.project(SIMD2(600, 400)))
                let corner = Self.projectX(100, 50, angle: Self.angle)
                #expect(Self.matches(Vec2(p.x / 2, p.y / 2), corner))
            } else {
                _ = rt.frame(at: 0)
            }
            let sibling = try #require(rt.element(byKey: "sibling"))
            #expect(abs(sibling.rect[0] - 300) < 0.01)
            let card = try #require(rt.element(byKey: "card"))
            let tl = Self.projectX(-100, -50, angle: Self.angle)
            let tr = Self.projectX(100, -50, angle: Self.angle)
            let bl = Self.projectX(-100, 50, angle: Self.angle)
            let br = Self.projectX(100, 50, angle: Self.angle)
            #expect(tr.x - tl.x < 200 && br.x - bl.x > 200)
            #expect(abs(card.rect[0] - bl.x) < 0.02 && abs(card.rect[1] - tl.y) < 0.02)
            #expect(abs(card.rect[0] + card.rect[2] - br.x) < 0.02)
            #expect(abs(card.rect[1] + card.rect[3] - br.y) < 0.02)
            #expect(rt.contains("card", x: br.x - 1, y: br.y - 2))
            #expect(!rt.contains("card", x: 299, y: tl.y + 1))
            #expect(rt.contains("card", x: tr.x - 2, y: tl.y + 2))
            #expect(!rt.contains("card", x: 200, y: 102))
            let turn = try #require(rt.hitGeometryByPath[card.path]?.turn)
            #expect(Self.matches(turn.unturn(tl), Vec2(100, 100)))
            #expect(Self.matches(turn.unturn(br), Vec2(300, 200)))
        }
    }

    @Test func hingeBackFacesAndNoninvertibleMatrices() throws {
        let plain: El<Void> = el()
        let hinge = Vec2(200, 240)
        let tilted = plain.rotateX(Self.angle).perspective(500)
        let hinged = try #require(tilted.resolvedTurn(rotate: 0, rotateY: 0, pivot: hinge, pixelsPerPoint: 1))
        #expect(Self.matches(hinged.apply(Vec2(100, 240)), Vec2(100, 240)))
        #expect(Self.turn(plain.rotateX(2 * .pi)) == .identity)
        for tilt: Float in [.pi / 2, -.pi / 2, .pi, -.pi, 2] {
            #expect(Self.turn(plain.rotateX(tilt)).isSingular)
        }
        var behind = SubtreeTransform3D.identity
        behind[15] = -1
        let singular: [Float] = [1,0,0,0.001, 1,0,0,0.001, 0,0,1,0, 0,0,0,1]
        for m in [Self.rotateX(.pi), Self.rotateX(.pi / 2), Self.cameraY(.pi, distance: 800),
                  Array(repeating: 0, count: 16), singular, behind] {
            let rt = Runtime(state: m, viewport: Vec2(300, 200)) { matrix, _ in
                el().size(300, 200).child(
                    el().key("card").absolute(x: 50, y: 50).size(120, 80).bg(.white)
                        .transform4x4(matrix).hit().child(text("hidden").key("label").selectable()))
            }
            let frame = rt.renderFrame(at: 0)
            #expect(!frame.instances.contains { $0.isPerspectiveLayer || $0.params.y == KIND_RECT })
            let card = try #require(rt.element(byKey: "card"))
            #expect(card.rect[2] == 0 && card.rect[3] == 0)
            #expect(!rt.contains("card", x: 110, y: 90))
            let label = try #require(rt.flatNodes.firstIndex { $0.key == "label" })
            #expect(rt.isTextHidden(label))
        }
        for a: Float in [.pi, -.pi] {
            let rt = Runtime(state: Self.rotateX(a), viewport: Vec2(300, 200)) { matrix, _ in
                el().size(300, 200).child(
                    el().key("front").absolute(x: 50, y: 50).size(120, 80).bg(.white)
                        .rotateX(.pi).transform4x4(matrix).hit())
            }
            let frame = rt.renderFrame(at: 0)
            #expect(frame.instances.contains { $0.params.y == KIND_RECT })
            #expect(rt.contains("front", x: 110, y: 90))
            let card = try #require(rt.element(byKey: "front"))
            #expect(abs(card.rect[2] - 120) < 0.05 && abs(card.rect[3] - 80) < 0.05)
        }
    }

    @Test func tweenAndLiveTiltUsePresentedPose() throws {
        let rt = Runtime(state: Float.zero, viewport: Vec2(300, 200)) { angle, _ in
            el().size(300, 200).child(
                el().key("card").absolute(x: 50, y: 50).size(120, 80).bg(.white)
                    .rotateX(angle).rotateXMotion(.tween(duration: 0.2, easing: .linear)))
        }
        _ = rt.renderFrame(at: 0)
        #expect(rt.presentedPose("card")?.rotateX == 0)
        rt.update(at: 0) { value, _ in value = 0.6 }
        _ = rt.renderFrame(at: 0)
        for i in 1...6 { _ = rt.renderFrame(at: Double(i) / 60) }
        let mid = try #require(rt.presentedPose("card"))
        #expect(mid.moving && abs(mid.rotateX - 0.3) < 0.05)
        for i in 7...26 { _ = rt.renderFrame(at: Double(i) / 60) }
        let end = try #require(rt.presentedPose("card"))
        #expect(!end.moving && abs(end.rotateX - 0.6) < 0.0001)
        rt.reducedMotion = true
        rt.update(at: 0.45) { value, _ in value = -0.4 }
        _ = rt.renderFrame(at: 0.46)
        #expect(rt.presentedPose("card")?.rotateX == -0.4)

        let angle = Live<Float>(0)
        let live = Runtime(state: true, viewport: Vec2(600, 300)) { bound, _ in
            var card: El<Bool> = el().key("live").absolute(x: 100, y: 100).size(200, 100)
                .bg(.white).rotateX(0.25).hit()
            if bound { card = card.liveRotateX(angle) }
            return el().size(600, 300).child(card).child(
                el().key("smooth").absolute(x: 400, y: 50).size(120, 80).bg(.black)
                    .liveRotateX(angle.smooth(Spring(duration: 0.25, bounce: 0))))
        }
        _ = live.renderFrame(at: 0)
        let before = live.commitCount
        #expect(live.presentedPose("live")?.rotateX == 0)
        angle.set(Self.angle)
        for i in 1...3 { _ = live.renderFrame(at: Double(i) / 60) }
        #expect(live.commitCount == before)
        #expect(live.presentedPose("live")?.rotateX == Self.angle)
        let moving = try #require(live.presentedPose("smooth"))
        #expect(moving.rotateX > 0 && moving.rotateX < Self.angle)
        let br = Self.projectX(100, 50, angle: Self.angle)
        #expect(live.contains("live", x: br.x - 1, y: br.y - 2))
        live.update(at: 0.06) { bound, _ in bound = false }
        _ = live.renderFrame(at: 0.06)
        #expect(live.presentedPose("live")?.rotateX == 0.25)
    }

    @Test func strictPaintKeepMatchesFreshGeometryAcrossEveryKindOfTurn() {
        func make() -> Runtime<Int> {
            let rt = Runtime(state: 0, viewport: Vec2(200, 200)) { step, _ in
                var card: El<Int> = el().key("card").absolute(x: 50, y: 50).size(80, 60).bg(.white).hit()
                    .child(el().key("dot").absolute(x: 10, y: 10).size(12, 12).bg(.black).hit())
                switch step {
                case 1: card = card.rotateX(0.4)
                case 2: card = card.rotateX(.pi / 2)
                case 3: card = card.rotate3D(1, 1, 0, 0.35)
                case 4: card = card.transform4x4(Self.cameraY(0.3, distance: 700))
                case 5: card = card.transform4x4([Float](repeating: 0, count: 16))
                default: break
                }
                return el().size(200, 200)
                    .child(el().key("static").absolute(x: 0, y: 0).size(20, 20).bg(.black))
                    .child(card)
            }
            rt.setPaintKeepStrict(true)
            return rt
        }
        let retained = make(), fresh = make()
        retained.setPaintKeepCopies(true)
        fresh.setPaintKeepCopies(false)
        for step in 0...6 {
            let now = Double(step) * 0.016
            if step > 0 {
                for rt in [retained, fresh] { rt.update(at: now) { $0 = step; $1.instant() } }
            }
            fresh.paintCommands = nil
            let baseline = fresh.renderFrame(at: now)
            let frame = retained.renderFrame(at: now)
            let equal = frame.instances == baseline.instances && frame.marks == baseline.marks
            #expect(equal, "mismatch at turn \(step)")
            #expect(retained.paintKeepMismatches == 0)
            #expect(retained.lastElements.map(\.rect) == fresh.lastElements.map(\.rect))
            #expect(retained.contains("dot", x: 65, y: 65) == fresh.contains("dot", x: 65, y: 65))
        }
    }

    @Test func memoEqualityIncludesAllTransformFields() throws {
        func same(_ a: El<Void>, _ b: El<Void>) throws -> Bool {
            let lhs = try #require(a._cold)
            let rhs = try #require(b._cold)
            return lhs.matchesPaintValues(rhs)
        }
        let plain: El<Void> = el()
        let a = plain.rotateX(0.3)
        #expect(try !same(a, plain.rotateX(0.4)))
        #expect(try !same(a, a.rotateXMotion(.tween(duration: 0.1, easing: .linear))))
        #expect(try same(plain.rotate3D(1, 0, 0, 0.3), plain.rotate3D(4, 0, 0, 0.3)))
        #expect(try !same(plain.rotate3D(1, 0, 0, 0.3), plain.rotate3D(0, 1, 0, 0.3)))
        #expect(try !same(plain.transform4x4(Self.rotateX(0.3)), plain.transform4x4(Self.rotateX(0.5))))
    }
}
