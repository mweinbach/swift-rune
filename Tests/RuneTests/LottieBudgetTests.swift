import Foundation
import Testing
@testable import Rune

@Suite("Lottie expansion limits")
struct LottieBudgetTests {
    private let rect = #"{"ty":"rc","p":[0,0],"s":[4,4],"r":0}"#
    private let fill = #"{"ty":"fl","c":[1,0,0,1],"o":100}"#

    private func repeated(_ item: String, _ count: Int) -> String {
        Array(repeating: item, count: count).joined(separator: ",")
    }

    private func document(_ layers: String, assets: String = "") -> String {
        #"{"w":100,"h":100,"fr":30,"ip":0,"op":400,"layers":[\#(layers)],"assets":[\#(assets)]}"#
    }

    private func shape(_ items: String) -> String { #"{"ty":4,"shapes":[\#(items)]}"# }

    private func precomp(_ layers: String, count: Int) -> String {
        let asset = #"{"id":"nested","layers":[\#(layers)]}"#
        return document(repeated(#"{"ty":0,"refId":"nested"}"#, count), assets: asset)
    }

    @Test func nestedRepeatersAndRepeatedPaint() {
        var nested = rect + "," + fill
        for _ in 0..<5 { nested = #"{"ty":"gr","it":[\#(nested),{"ty":"rp","c":64,"tr":{"p":[1,0]}}]}"# }
        #expect(nested.utf8.count < 2_048)
        let many = repeated(rect, 80) + "," + repeated(fill, 80)
        for group in [nested, many] {
            #expect(throws: LottieError.shapeLimitExceeded(max: LottieLimits().maxShapes)) {
                try LottieAnimation.fromJsonStr(document(shape(group)))
            }
        }
    }

    @Test func precompChargesEachCopy() {
        let vertices = (0..<1_000).map { "[\($0),0]" }.joined(separator: ",")
        let path = #"{"ty":"sh","ks":{"k":{"c":true,"v":[\#(vertices)]}}}"#
        let manyVerts = precomp(shape(path + "," + fill), count: 200)
        #expect(throws: LottieError.vertexLimitExceeded(max: LottieLimits().maxTotalVertices)) {
            try LottieAnimation.fromJsonStr(manyVerts)
        }
        let keys = (0..<400).map { #"{"t":\#($0),"s":[\#($0.isMultiple(of: 2) ? 100 : 50)]}"# }.joined(separator: ",")
        let layer = #"{"ty":4,"ks":{"o":{"a":1,"k":[\#(keys)]}},"shapes":[\#(rect),\#(fill)]}"#
        let manyKeys = precomp(layer, count: 200)
        #expect(throws: LottieError.keyframeLimitExceeded(max: LottieLimits().maxTotalKeyframes)) {
            try LottieAnimation.fromJsonStr(manyKeys)
        }
    }

    @Test func paintAndGradientStorage() throws {
        let stops = (0..<32).map { "\(Double($0) / 31),1,0,0" }.joined(separator: ",")
        func gradient(_ frames: Int, _ copies: Int) -> String {
            let keys = (0..<frames).map { #"{"t":\#($0),"s":[\#(stops)]}"# }.joined(separator: ",")
            let fill = #"{"ty":"gf","s":[0,0],"e":[10,0],"g":{"p":32,"k":{"a":1,"k":[\#(keys)]}}}"#
            return document(shape(repeated(rect, copies) + "," + fill))
        }
        let colorFrames = (0..<1_000).map { #"{"t":\#($0),"s":[1,0,0,1]}"# }.joined(separator: ",")
        let solid = #"{"ty":"fl","c":{"a":1,"k":[\#(colorFrames)]}}"#
        for json in [gradient(300, 200), document(shape(repeated(rect, 100) + "," + solid))] {
            #expect(throws: LottieError.keyframeLimitExceeded(max: LottieLimits().maxTotalKeyframes)) {
                try LottieAnimation.fromJsonStr(json)
            }
        }
        let small = try LottieAnimation.fromJsonStr(gradient(10, 20))
        #expect(small.estimatedBytes >= 20 * 10 * 32 * 20)
    }

    @Test func hiddenNullAndSharedPrecomps() {
        var assets: [String] = []
        for level in 0..<14 {
            let child = #"{"ty":0,"refId":"p\#(level + 1)"}"#
            assets.append(#"{"id":"p\#(level)","layers":[\#(child),\#(child)]}"#)
        }
        assets.append(#"{"id":"p14","layers":[{"hd":true}]}"#)
        let dag = document(#"{"ty":0,"refId":"p0"}"#, assets: assets.joined(separator: ","))
        for json in [dag, precomp(repeated("null", 2_500), count: 32),
                     precomp(repeated(#"{"hd":true}"#, 2_500), count: 32)] {
            #expect(throws: LottieError.layerLimitExceeded(max: LottieLimits().maxLayers)) {
                try LottieAnimation.fromJsonStr(json)
            }
        }
        var limits = LottieLimits()
        limits.maxLayers = 20
        let mattes = repeated(#"{"ty":4,"td":1,"shapes":[]}"#, 10) + #",{"ty":1,"sw":1,"sh":1}"#
        #expect(throws: LottieError.layerLimitExceeded(max: 20)) {
            try LottieAnimation.fromJsonStr(precomp(mattes, count: 5), limits: limits)
        }
    }

    @Test func matteWalkIsBoundedAndEmptyResultsAreCached() throws {
        func json(_ groups: Int, _ consumers: Int) -> String {
            let empty = repeated(#"{"ty":"gr","it":[]}"#, groups)
            let matte = #"{"ind":1,"ty":4,"td":1,"shapes":[\#(empty)]}"#
            let consumer = #"{"ty":1,"sw":10,"sh":10,"tt":1,"tp":1}"#
            return document(matte + "," + repeated(consumer, consumers))
        }
        #expect(throws: LottieError.shapeLimitExceeded(max: LottieLimits().maxShapes)) {
            try LottieAnimation.fromJsonStr(json(70_000, 1))
        }
        let cached = try LottieAnimation.fromJsonStr(json(200, 500))
        #expect(cached.scene.nodes.count == 500)
    }
}
