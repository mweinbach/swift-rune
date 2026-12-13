import Foundation
import Testing
@testable import Rune

@Suite("JKL overlap, correlation and transport boundaries")
struct ShuttleBoundaryTests {
    @Test func finalOverlapKeepsTheAudibleHalfWindowInBothDirections() throws {
        let source = try CallbackPcmSource(sampleRate: 8_000, channels: 1, samples: [Float](repeating: 1, count: 41))
        let config = try ShuttleConfig(sampleRate: 8_000, channels: 1, totalFrames: 41,
                                       declickFrames: 0, olaWindowFrames: 64)
        for rate in [ShuttleRate.fwd2x, .rev2x] {
            let shuttle = ShuttleTransport(config: config)
            shuttle.handleEvent(.seekFrame(rate.isReverse ? 41 : 0))
            shuttle.handleEvent(.setRate(rate))
            var samples = [Float](repeating: -1, count: 48)
            let rendered = try samples.withUnsafeMutableBufferPointer { try shuttle.render(source, into: $0) }
            #expect(rendered == 48)
            #expect(shuttle.state == .paused(positionFrames: rate.isReverse ? 0 : 41))
            #expect(samples[0] == 0)
            #expect(abs(samples[16] - 0.5) < 0.00001)
            #expect(samples[31] > 0.997 && samples[31] < 1)
            #expect(samples.dropFirst(32).allSatisfy { $0 == 0 })
        }
    }

    @Test func silentReferenceChannelKeepsTheNominalGrainAnchor() throws {
        let source = try CallbackPcmSource(sampleRate: 8_000, channels: 2, totalFrames: 256) { start, buffer in
            for i in 0..<(buffer.count / 2) {
                buffer[i * 2] = 0
                buffer[i * 2 + 1] = Float(Int(start) + i) / 256
            }
            return buffer.count / 2
        }
        let config = try ShuttleConfig(sampleRate: 8_000, channels: 2, totalFrames: 256,
                                       declickFrames: 0, olaWindowFrames: 64)
        let shuttle = ShuttleTransport(config: config)
        shuttle.handleEvent(.setRate(.fwd2x))
        var samples = [Float](repeating: -1, count: 128)
        try shuttle.render(source, into: &samples)
        // At the middle of the second overlap the old and new grains have
        // equal weights. Their right-channel samples come from 48 and 80.
        #expect(samples[96] == 0)
        #expect(abs(samples[97] - 0.25) < 0.00001)
        #expect(shuttle.positionFrames == 128)
    }

    @Test func mutedShuttleDoesNotRestartThePauseFadeAtTheBoundary() throws {
        let source = try CallbackPcmSource(sampleRate: 8_000, channels: 1, samples: [Float](repeating: 1, count: 16))
        let config = try ShuttleConfig(sampleRate: 8_000, channels: 1, totalFrames: 16, declickFrames: 8)
        let shuttle = ShuttleTransport(config: config)
        shuttle.handleEvent(.pressL)
        var lead = [Float](repeating: 0, count: 12)
        try shuttle.render(source, into: &lead)
        #expect(lead.last == 1)
        shuttle.handleEvent(.setRate(.fwd8x))
        var ending = [Float](repeating: -1, count: 8)
        try shuttle.render(source, into: &ending)
        #expect(ending[0] > 0.95)
        #expect(abs(ending[3] - 0.5) < 0.00001)
        #expect(ending.last == 0)
        #expect(shuttle.state == .paused(positionFrames: 16))
    }
}
