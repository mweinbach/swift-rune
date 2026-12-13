// crates/rune/src/runtime/motion/rest_within_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Live spring settling")
struct RuntimeRestWithinTests {
    private enum Mode {
        case standard, binding(Float), animation(Float), halfDevicePixel
        case pulse, thresholdThenRest, restThenThreshold

        func binding(_ offset: Live<Vec2>, scale: Float) -> Binding<Vec2> {
            let slide = Spring(duration: 0.30, bounce: 0)
            let enter = Spring(duration: 0.15, bounce: 0)
            switch self {
            case .standard: return offset.smooth(slide)
            case .binding(let limit): return offset.smooth(slide).restWithin(limit)
            case .animation(let limit):
                return offset.smoothWith(Anim<Float>(curve: .spring(slide)).restWithin(limit))
            case .halfDevicePixel: return offset.smooth(slide).restWithin(0.5 / scale)
            case .pulse: return offset.smooth(enter).rest(slide)
            case .thresholdThenRest: return offset.smooth(enter).restWithin(0.25).rest(slide)
            case .restThenThreshold: return offset.smooth(enter).rest(slide).restWithin(0.25)
            }
        }
    }

    private final class Strip {
        let offset: Live<Vec2>
        let rt: Runtime<Void>
        var now = 0.0
        init(_ mode: Mode, initial: Vec2 = .zero) {
            let offset = Live(initial)
            self.offset = offset
            rt = Runtime(state: (), viewport: Vec2(390, 200), pixelScale: 2) { _, cx in
                col().sizeFull().child(el().key("strip").size(390, 200)
                    .liveOffset(mode.binding(offset, scale: cx.env().scale)))
            }
            _ = rt.frame(at: 0)
        }

        func frame() {
            now += 1.0 / 120
            _ = rt.frame(at: now)
        }

        private func track() throws -> NodeId {
            let strip = try #require(rt.flatNodes.first { $0.key == "strip" })
            return Runtime<Void>.LiveKey(path: strip.path, target: .offset).id
        }

        func settle(limit: Int = 240) throws -> [Float] {
            let id = try track()
            var samples = [Float]()
            for _ in 0..<limit {
                frame()
                let value = try #require(rt.liveStore.get(id, Props.OFFSET))
                samples.append(value.x)
                if !rt.isAnimating { break }
            }
            #expect(!rt.isAnimating)
            #expect(!rt.liveStore.isAnimating(id, Props.OFFSET))
            #expect(rt.liveStore.get(id, Props.OFFSET) == Vec2.zero)
            let speed: Vec2? = rt.liveStore.velocity(id, Props.OFFSET)
            #expect(speed == .zero)
            return samples
        }

        func slide() throws -> [Float] {
            offset.snap(Vec2(-390, 0))
            frame()
            let id = try track()
            #expect(rt.liveStore.get(id, Props.OFFSET) == Vec2(-390, 0))
            #expect(!rt.isAnimating)
            offset.setWithVelocity(.zero, velocity: .zero)
            return try settle()
        }

        func pulse() throws -> [Float] {
            offset.pulse(active: Vec2(300, 0), rest: .zero, holdSeconds: 0.05)
            return try settle(limit: 360)
        }
    }

    @Test func halfPixelEndsTheFineTailWithoutChangingEarlierSamples() throws {
        let normal = try Strip(.standard).slide()
        let short = try Strip(.binding(0.25)).slide()
        let animation = try Strip(.animation(0.25)).slide()
        #expect(normal.count >= 80)
        #expect(normal.count - short.count >= 20)
        let outside = try #require(short.lastIndex { abs($0) >= 0.25 })
        #expect(short.count - outside - 1 <= 2)
        #expect(animation == short)
        #expect(short.dropLast().map(\.bitPattern) == normal.prefix(short.count - 1).map(\.bitPattern))
    }

    @Test func nonPositiveAndNonFiniteThresholdsKeepDefaultTiming() throws {
        let normal = try Strip(.standard).slide()
        for invalid: Float in [0, -0.0, -0.25, .nan, .infinity, -.infinity] {
            let values = try Strip(.binding(invalid)).slide()
            #expect(values == normal)
        }
    }

    @Test func insideTheThresholdALiveUpdateSettlesOnItsFirstFrame() throws {
        let strip = Strip(.binding(0.25), initial: Vec2(-0.1, 0))
        strip.offset.set(.zero)
        let samples = try strip.settle(limit: 1)
        #expect(samples == [0])
    }

    @Test func pulseReturnUsesThresholdInEitherModifierOrder() throws {
        let normal = try Strip(.pulse).pulse()
        let first = try Strip(.thresholdThenRest).pulse()
        let last = try Strip(.restThenThreshold).pulse()
        #expect((first.max() ?? 0) > 1)
        #expect(first == last)
        #expect(normal.count - first.count >= 15)
    }

    @Test func scaleChangeRecomputesHalfPixelThreshold() throws {
        let strip = Strip(.halfDevicePixel)
        let high = try strip.slide()
        strip.rt.setViewport(Vec2(390, 200), pixelScale: 1)
        strip.frame()
        let low = try strip.slide()
        #expect(low.count < high.count)
    }
}
