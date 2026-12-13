import Testing
@testable import Rune

struct X11ResizeSyncTests {
    typealias Value = X11SyncCounterValue

    @Test func countersPreserveBothSignedAndUnsignedWireHalves() {
        for raw in [Int64.min, .min + 1, -4_294_967_296, -1, 0, 1, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff, .max] {
            let value = Value(raw)
            #expect(value.value == raw)
            #expect(value.isZero == (raw == 0))
            #expect(value.hi == Int32(truncatingIfNeeded: raw >> 32))
            #expect(value.lo == UInt32(truncatingIfNeeded: raw))
        }
    }

    @Test func clientMessagePreservesSignExtensionAndFiltersProtocol() throws {
        func parse(type: UInt32 = 9, format: Int32 = 32, atom: Int64 = 13,
                   lo: Int64 = -2, hi: Int64 = -1) -> X11SyncRequest? {
            X11SyncRequest(messageType: type, wmProtocols: 9, format: format, syncRequest: 13,
                           data: (atom, -1, lo, hi, 0))
        }
        let signed = try #require(parse())
        #expect(signed.counter == Value(hi: -1, lo: .max - 1))
        #expect(signed.timestamp == .max)
        #expect(parse(lo: 0xffff_fffe, hi: 0xffff_ffff) == signed)
        #expect(parse(lo: 0, hi: 0) == nil)
        #expect(parse(type: 8) == nil)
        #expect(parse(format: 16) == nil)
        #expect(parse(atom: 12) == nil)
    }

    @Test func acknowledgesExactlyOnceAfterPairedConfigureAndPresentation() {
        var state = X11ResizeSync.idle
        let value = Value(0x8123_4567)
        #expect(state.step(.configureNotify) == nil)
        #expect(state.step(.request(value)) == nil)
        #expect(state.step(.presented) == nil)
        #expect(state == .pending(value, waitedTurn: false))
        #expect(state.step(.configureNotify) == nil)
        #expect(state == .ready(value))
        #expect(state.step(.presented) == value)
        #expect(state == .idle)
        #expect(state.step(.presented) == nil)
        #expect(state.step(.turnFinished) == nil)
    }

    @Test func coalescesTheLatestRequestEvenIfWindowManagerRestarts() {
        var state = X11ResizeSync.idle
        for raw in [Int64(110), 111, 1, 0] {
            #expect(state.step(.request(Value(raw))) == nil)
            #expect(state.step(.configureNotify) == nil)
        }
        #expect(state.step(.presented) == Value(1))
        #expect(state.step(.turnFinished) == nil)
        #expect(state.step(.request(Value(0))) == nil)
        #expect(state == .idle)
    }

    @Test func skippedFramesAndMissingConfiguresReleaseTheWindowManager() {
        var state = X11ResizeSync.idle
        #expect(state.step(.request(Value(4))) == nil)
        #expect(state.step(.configureNotify) == nil)
        #expect(state.step(.turnFinished) == Value(4))
        #expect(state.step(.request(Value(5))) == nil)
        #expect(state.step(.turnFinished) == nil)
        #expect(state.step(.turnFinished) == Value(5))
        #expect(state.step(.request(Value(6))) == nil)
        #expect(state.step(.turnFinished) == nil)
        #expect(state.step(.configureNotify) == nil)
        #expect(state.step(.presented) == Value(6))
        #expect(state.step(.turnFinished) == nil)
    }

    @Test func deferredResizeCoalescesAndCancelsRoundTrips() {
        let a = SIMD2<UInt32>(300, 200)
        let b = SIMD2<UInt32>(400, 300)
        let c = SIMD2<UInt32>(500, 400)
        var state = PendingSurfaceResize<SIMD2<UInt32>>()
        #expect(state.effective(a) == a)
        #expect(state.stage(configured: a, next: a) == false)
        #expect(state.stage(configured: a, next: b) == true)
        #expect(state.isPending)
        #expect(state.stage(configured: a, next: b) == false)
        #expect(state.stage(configured: a, next: c) == true)
        #expect(state.effective(a) == c)
        #expect(state.stage(configured: a, next: a) == true)
        #expect(!state.isPending)
        #expect(state.take() == nil)
        #expect(state.stage(configured: a, next: b) == true)
        #expect(state.take() == b)
        #expect(!state.isPending)
        #expect(state.stage(configured: b, next: c) == true)
        state.clear()
        #expect(!state.isPending)
        #expect(state.effective(b) == b)
    }
}
