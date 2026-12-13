import Foundation
import Testing
@testable import Rune

@Suite("Windows playback transitions")
struct WindowsPlaybackMachineTests {
    typealias W = WindowsVideoState

    @Test func parkedSeekOpensAtTheRequestedPointAndWaitsForAPicture() {
        for exact in [false, true] {
            var phase = W.Phase()
            #expect(W.step(&phase, .seek(to: 5, exact: exact)) == [.seek(to: 5, exact: exact)])
            #expect(phase.isSeeking)
            #expect(W.step(&phase, .open(play: true)) == [.open(at: 5, exact: exact)])
            #expect(phase == .opening(at: 5, play: true, seeking: true))
            #expect(W.step(&phase, .opened).isEmpty)
            #expect(phase == .buffering(at: 5, play: true, seeking: true))
            let clock = W.Anchor(at: 11, pos: 4.5, rate: 0.5)
            #expect(W.step(&phase, .shown(pts: 4.49, target: 11, lead: 0.01, rate: 0.5)) == [.clock(clock)])
            #expect(phase == .playing(clock: clock))
            #expect(!phase.isSeeking)
            #expect(W.step(&phase, .released(at: 6)) == [.clock(nil)])
            #expect(phase == .idle(at: 6, seek: nil))
            #expect(W.step(&phase, .open(play: false)) == [.open(at: 6, exact: true)])
        }
    }

    @Test func pauseWhileOpeningHoldsAtTheFirstActualPTS() {
        var p = W.Phase.opening(at: 3.2, play: true, seeking: false)
        #expect(W.step(&p, .pause(at: 1)).isEmpty)
        #expect(W.step(&p, .opened).isEmpty)
        #expect(W.step(&p, .shown(pts: 3.1, target: 1, lead: 0.1, rate: 1)).isEmpty)
        #expect(p == .paused(at: 3.1))
        let anchor = W.Anchor(at: 2, pos: 3.2, rate: 2)
        #expect(W.step(&p, .play(target: 2, lead: 0.1, rate: 2)) == [.clock(anchor)])
        #expect(W.step(&p, .pause(at: 3.4)) == [.clock(nil)])
        #expect(p == .paused(at: 3.4))
    }

    @Test func playingSeekStopsTheClockUntilPresentationAndPausedSeeksStayPaused() {
        var p = W.Phase.playing(clock: .init(at: 4, pos: 1, rate: 1))
        #expect(W.step(&p, .seek(to: 6, exact: false)) == [.clock(nil), .seek(to: 6, exact: false)])
        #expect(p == .buffering(at: 6, play: true, seeking: true))
        #expect(W.step(&p, .ended(at: 6)).isEmpty)
        #expect(p == .ended(at: 6))
        for start in [W.Phase.paused(at: 3), .ended(at: 6)] {
            p = start
            #expect(W.step(&p, .seek(to: 7, exact: true)) == [.seek(to: 7, exact: true)])
            #expect(p == .buffering(at: 7, play: false, seeking: true))
            #expect(W.step(&p, .ended(at: 7)).isEmpty)
            #expect(p == .paused(at: 7))
        }
    }

    @Test func steppingAlwaysPausesAndSeeksExactly() {
        let clock = W.Anchor(at: 2, pos: 1, rate: 1)
        for start in [W.Phase(), .opening(at: 1, play: true, seeking: true),
                      .buffering(at: 1, play: true, seeking: true), .playing(clock: clock),
                      .paused(at: 1), .ended(at: 1)] {
            var phase = start
            let effects = W.step(&phase, .step(to: 0.9))
            #expect(phase.isSeeking)
            #expect(effects.last == .seek(to: 0.9, exact: true))
            #expect(effects.count == (start.clock == nil ? 1 : 2))
            switch start {
            case .idle: #expect(phase == .idle(at: 0.9, seek: .exact))
            case .opening: #expect(phase == .opening(at: 0.9, play: false, seeking: true))
            default: #expect(phase == .buffering(at: 0.9, play: false, seeking: true))
            }
        }
    }

    @Test func stalledResumedSyncedAndRetimedClocksRespectCurrentRate() {
        var p = W.Phase.playing(clock: .init(at: 11, pos: 1, rate: 0.5))
        let heard = W.Anchor(at: 12, pos: 1.52, rate: 0.5)
        #expect(W.step(&p, .synced(clock: heard)).isEmpty)
        #expect(p == .playing(clock: heard))
        #expect(W.step(&p, .synced(clock: .init(at: 0, pos: 8, rate: 2))).isEmpty)
        #expect(p == .playing(clock: heard))
        #expect(W.step(&p, .rate(target: 13, rate: 2)) == [.clock(.init(at: 13, pos: 2.02, rate: 2))])
        #expect(W.step(&p, .resumed(target: 15, at: 3, lead: 0.02)) == [.clock(.init(at: 15, pos: 3.02, rate: 2))])
        #expect(W.step(&p, .stalled(at: 3.3)) == [.clock(nil)])
        #expect(p == .buffering(at: 3.3, play: true, seeking: false))
        #expect(!p.isSeeking)
        #expect(W.step(&p, .shown(pts: 3.5, target: 16, lead: 0, rate: 2)) == [.clock(.init(at: 16, pos: 3.5, rate: 2))])
        #expect(W.step(&p, .ended(at: 4)) == [.clock(nil)])
        #expect(p == .ended(at: 4))
        #expect(W.step(&p, .failed) == [.clock(nil)])
        for event in [W.Event.opened, .play(target: 4, lead: 0, rate: 1), .step(to: 0), .failed, .released(at: 2)] {
            #expect(W.step(&p, event).isEmpty)
            #expect(p == .failed)
        }
    }

    @Test func decoderClockAppliesKeyframeModeOnceAndWaitsOnlyForVideo() {
        var player = WindowsPlaybackClock()
        var request = MediaRequest(source: .parse("https://example.test/clip.mp4"), playing: true, muted: false,
                                   volume: 0.5, seekExact: false)
        player.open()
        player.transport(request, seek: 4, position: 4, video: true, now: 5)
        #expect(player.phase.isSeeking)
        #expect(player.phase.pictureTarget == 4)
        #expect(player.phase.clock == nil)
        #expect(!player.exact)
        #expect(player.shown(pts: 3.5, target: 6, lead: 0.1) == .init(at: 6, pos: 3.6, rate: 1))
        #expect(player.exact)
        #expect(player.shown(pts: 3.75, target: 7, lead: 0.1) == nil)
        request.rate = 2
        player.transport(request, seek: nil, position: 4, video: true, now: 8)
        #expect(player.phase.clock == .init(at: 8, pos: 4, rate: 2))
        var sound = WindowsPlaybackClock()
        sound.open()
        sound.transport(request, seek: 1, position: 1, video: false, now: 2)
        #expect(sound.phase.clock == .init(at: 2, pos: 1, rate: 2))
        sound.ended(at: 5)
        #expect(sound.phase == .ended(at: 5))
    }

    @Test func publicClockWrapsAcrossLoopsWhileTheDecoderKeepsUnwrappedTime() {
        var clock = WindowsPlaybackClock()
        let request = MediaRequest(source: .parse("https://example.test/sound.wav"), kind: .audio, playing: true)
        clock.open()
        clock.transport(request, seek: 1, position: 1, video: false, now: 2)
        #expect(clock.liveTime(at: 2.125, duration: 2) == 1.125)
        #expect(clock.liveTime(at: 7.25, duration: 2) == 0.25)
        #expect(clock.liveTime(at: 0.5, duration: 2) == 1.5)
        #expect(clock.liveTime(at: 2, duration: 0) == nil)
        #expect(clock.liveTime(at: 2, duration: nil) == nil)
        #expect(clock.liveTime(at: .infinity, duration: 2) == nil)
        clock.ended(at: 2)
        #expect(clock.liveTime(at: 11, duration: 2) == nil)
    }

    @Test func mediaFoundationTransferMatchesG22AcrossVideoAndThumbnailPaths() throws {
        for matrix: Int32 in [1, 2] {
            for full in [true, false] {
                let (format, color) = W.mfPictureColor(nominalRange: full ? 1 : 2, yuvMatrix: matrix, cropHeight: 1080)
                #expect(color.matrix == (matrix == 1 ? .bt709 : .bt601))
                #expect(color.transfer == .srgb)
                #expect(color.gamut == .srgb)
                let layer = W.layerInputSpace(matrix: color.matrix, format: format)
                #expect(layer.fullRange == full)
                #expect(layer.uses709 == (matrix == 1))
                let lo: UInt8 = full ? 0 : 16
                let hi: UInt8 = full ? 255 : 235
                var mismatches = 0
                for y in lo...hi {
                    let expected = UInt8((Float(y - lo) * 255 / Float(hi - lo)).rounded())
                    let rgb = ByteFrame.nv12Reference(y: y, cb: 128, cr: 128, format: format, color: color)
                    let display = UInt8(clamping: Int((SurfaceColorInfo.srgbEncode(rgb.x) * 255).rounded()))
                    let frame = try ByteFrame(width: 2, height: 2, format: format, color: color,
                                              planes: [Data(repeating: y, count: 4), Data([128, 128])])
                    let rgba = try VideoNV12Converter.byteFrameToRGBA(frame).get().rgba
                    if display != expected || Array(rgba.prefix(4)) != [expected, expected, expected, 255] {
                        mismatches += 1
                    }
                }
                #expect(mismatches == 0)
            }
        }
        #expect(W.mfPictureColor(nominalRange: nil, yuvMatrix: nil, cropHeight: 719).1.matrix == .bt601)
        #expect(W.mfPictureColor(nominalRange: nil, yuvMatrix: 0, cropHeight: 720).1.matrix == .bt709)
        #expect(W.layerInputSpace(matrix: .bt2020, format: .p010Video) == .studioG22Bt709)
        #expect(W.layerInputSpace(matrix: .bt2020, format: .p010Full) == .fullG22Bt709)
    }
}
