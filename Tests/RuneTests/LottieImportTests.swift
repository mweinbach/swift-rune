import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Bodymovin composition import")
struct LottieImportTests {
    private func xCoordinates(_ shape: Shape) -> [Float] {
        shape.ops.flatMap { op -> [Float] in
            switch op {
            case .hidden: return []
            case let .segment(a, b, _, _, _): return [a.x, b.x]
            case .rect(let r, _, _), .rectGradient(let r, _, _): return [r[0], r[0] + r[2]]
            case .stroke(let p, _, _, _, _), .strokeStyled(let p, _, _, _, _),
                 .fill(let p, _), .fillGradient(let p, _): return p.map(\.x)
            case .fillCompound(let c, _, _), .fillCompoundGradient(let c, _, _): return c.flatMap { $0.map(\.x) }
            case .fillArea(let a, _), .fillAreaGradient(let a, _): return a.contours.flatMap { $0.map(\.x) }
            case .fillDiagram(let spec, let offset, _, _):
                return spec.flattenContours().flatMap { contour in contour.map { $0.x + offset.x } }
            case .tris(let p, _): return p.map(\.x)
            }
        }
    }

    @Test func movingBoxMetadataEasingAndMarkers() throws {
        let anim = try LottieAnimation.fromJsonStr(LottieFixtures.movingBox)
        #expect(anim.name == "Moving Box" && anim.size == Vec2(200, 100))
        #expect(anim.frameRate == 60 && anim.durationSecs == 1 && anim.frameCount == 60)
        #expect(anim.markers.count == 2 && anim.warnings.isEmpty)
        #expect(anim.marker("intro")?.endFrame == 30)
        #expect(anim.frameToSecs(30) == 0.5 && anim.secsToFrame(0.5) == 30)
        #expect(anim.frameToSecs(.infinity) == 0 && anim.secsToFrame(.nan) == 0)
        #expect(anim.sampleFrame(30) == anim.sampleShape(0.5))
        let x0 = try #require(xCoordinates(anim.sampleShape(0)).min())
        let xm = try #require(xCoordinates(anim.sampleShape(0.5)).min())
        let x1 = try #require(xCoordinates(anim.sampleShape(1)).min())
        #expect(abs(x0 - 10) <= 0.5 && abs(x1 - 170) <= 0.5)
        #expect(xm > 110 && xm < 165)
    }

    @Test func gradientDashTrimStarAndParent() throws {
        let anim = try LottieAnimation.fromJsonStr(LottieFixtures.rich)
        let start = anim.sampleShape(0)
        #expect(start.ops.contains { if case .fillCompoundGradient = $0 { true } else { false } })
        #expect(start.ops.contains { if case .strokeStyled = $0 { true } else { false } })
        #expect(start != anim.sampleShape(1))
    }

    @Test func precompMaskAndMatte() throws {
        let anim = try LottieAnimation.fromJsonStr(LottieFixtures.clipped)
        let right = try #require(xCoordinates(anim.sampleShape(0)).max())
        #expect(right <= 40.5)
    }

    @Test func unsupportedFeaturesWarnOncePerKind() throws {
        let anim = try LottieAnimation.fromJsonStr(LottieFixtures.unsupported)
        let counts = Dictionary(uniqueKeysWithValues: anim.warnings.map { ($0.kind, $0.count) })
        #expect(counts[.textLayerSkipped] == 2)
        #expect(counts[.imageLayerSkipped] != nil)
        #expect(counts[.unsupportedBlendMode] != nil)
        #expect(counts[.expressionIgnored] != nil)
        #expect(!anim.sampleShape(0).isEmpty)
    }

    @Test func invalidInputFailsBeforeUnboundedAllocation() throws {
        let moving = LottieFixtures.movingBox
        var limits = LottieLimits()
        limits.maxBytes = 32
        #expect(throws: LottieError.inputTooLarge(bytes: moving.utf8.count, max: 32)) {
            try LottieAnimation.fromJsonStr(moving, limits: limits)
        }
        limits = .init()
        limits.maxJsonDepth = 16
        let nested = String(repeating: "[", count: 200_000)
        #expect(throws: LottieError.jsonDepthExceeded(max: 16)) {
            try LottieAnimation.fromJsonStr(nested, limits: limits)
        }
        limits = .init()
        limits.maxJsonValues = 8
        #expect(throws: LottieError.jsonNodeLimitExceeded(max: 8)) {
            try LottieAnimation.fromJsonStr(moving, limits: limits)
        }
        let invalid = ["{", "[]", moving + "false", "[1,]", #"{ "w":true, "h":1, "fr":1, "ip":0, "op":1 }"#,
                       #"{"w":1,"h":1,"fr":1,"ip":0,"op":1,"nm":"\uD800"}"#,
                       #"{"w":1,"h":1,"fr":1,"ip":0,"op":01}"#]
        for input in invalid { #expect(throws: LottieError.self) { try LottieAnimation.fromJsonStr(input) } }
        #expect(throws: LottieError.dimensionOutOfBounds(width: 0, height: 4, max: limits.maxDimension)) {
            try LottieAnimation.fromJsonStr(#"{"w":0,"h":4,"fr":1,"ip":0,"op":1}"#)
        }
        #expect(throws: LottieError.invalidFrameRate(1_001)) {
            try LottieAnimation.fromJsonStr(#"{"w":4,"h":4,"fr":1001,"ip":0,"op":1}"#)
        }
        for (start, end) in [(2.0, 1.0), (-1e308, 1e308), (0, 1e100)] {
            #expect(throws: LottieError.invalidFrameRange(inFrame: start, outFrame: end)) {
                try LottieAnimation.fromJsonStr(#"{"w":4,"h":4,"fr":60,"ip":\#(start),"op":\#(end)}"#)
            }
        }
        #expect(throws: LottieError.precompDepthExceeded(max: 16)) {
            try LottieAnimation.fromJsonStr(LottieFixtures.cycle)
        }
        limits = .init()
        limits.maxKeyframes = 1
        #expect(throws: LottieError.keyframeLimitExceeded(max: 1)) {
            try LottieAnimation.fromJsonStr(moving, limits: limits)
        }
        limits = .init()
        limits.maxVertices = 2
        #expect(throws: LottieError.vertexLimitExceeded(max: 2)) {
            try LottieAnimation.fromJsonStr(LottieFixtures.triangle, limits: limits)
        }
    }

    @Test func negativeScaleRepeaterIsFinite() throws {
        let anim = try LottieAnimation.fromJsonStr(LottieFixtures.negativeRepeater)
        func check(_ nodes: [VectorNode]) {
            for node in nodes {
                switch node {
                case .shape(let s): #expect(s.transform.sample(0).toAffine().isFinite)
                case .group(let g):
                    #expect(g.transform.sample(0).toAffine().isFinite)
                    check(g.children)
                }
            }
        }
        check(anim.scene.nodes)
        let xs = xCoordinates(anim.sampleShape(0))
        #expect(!xs.isEmpty && xs.allSatisfy(\.isFinite))
    }

    @Test func splitTracksSpatialTangentsAndNegativeTime() throws {
        let parser = LottieLowering(.init())
        let time = LottieTimeMap(compIp: 10, frameRate: 10)
        func decode(_ text: String) throws -> LottieJSON { try LottieJSON.parse(Array(text.utf8), limits: .init()) }
        let split = try decode(#"{"s":true,"x":{"k":[{"t":0,"s":[0],"e":[20]},{"t":20}]},"y":{"k":5}}"#)
        let track = try parser.vec(split, .zero, 1, time)
        #expect(track.sample(0) == Vec2(10, 5))
        #expect(track.sample(0.5) == Vec2(15, 5))
        let spatial = try decode(#"{"k":[{"t":10,"s":[0,0],"to":[0,10],"ti":[0,10]},{"t":20,"s":[10,0]}]}"#)
        let arc = try parser.vec(spatial, .zero, 1, time)
        #expect(arc.keyCount == 13 && arc.sample(0.5) == Vec2(5, 7.5))
        let title = try LottieAnimation.fromJsonStr(#"{"w":4,"h":4,"fr":30,"ip":5,"op":15,"nm":" \uD83D\uDE80 "}"#)
        #expect(title.name == "🚀" && title.secsToFrame(-10) == 5)
    }
}
