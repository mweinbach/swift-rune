// crates/rune/src/window/handle/attention_tests.rs and platform/macos/attention_tests.rs
import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Desktop user attention")
struct WindowAttentionTests {
    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [WindowHandleRequest] = []
        func record(_ request: WindowHandleRequest) { lock.withLock { events.append(request) } }
        var recorded: [WindowHandleRequest] { lock.withLock { events } }
    }

    @Test func unboundHandleQueuesInOrderAndClosedHandleRejectsRequests() {
        let handle = WindowHandle(key: "alert")
        handle.flash(true)
        handle.requestAttention(.informational)
        handle.requestAttention(.critical)
        handle.requestAttention(nil)
        handle.flash(false)
        let queued = handle.takeHeadless()
        #if os(WASI)
        #expect(queued.isEmpty)
        #else
        #expect(queued.map(\.slot) == [0, 0, 0, 0, 0])
        #expect(queued.map(\.request) == [
            .requestAttention(.informational), .requestAttention(.informational),
            .requestAttention(.critical), .requestAttention(nil), .requestAttention(nil)
        ])
        #endif
        #expect(!handle.headlessPending)
        #expect(handle.markClosed())
        handle.requestAttention(.critical)
        handle.requestAttention(nil)
        handle.flash(true)
        #expect(handle.takeHeadless().isEmpty)
        #expect(!handle.headlessPending)
    }

    #if !os(WASI)
    @Test func onlyAttentionRequestsAreDeliveredWithoutFocusOrVisibilityEffects() {
        let sink = Sink()
        let handle = WindowHandle(key: "alert")
        handle.requestAttention(.critical)
        handle.bind(slot: 8, dispatch: { slot, request in
            if slot == 8 { sink.record(request) }
        })
        handle.flash(false)
        #expect(sink.recorded == [.requestAttention(.critical), .requestAttention(nil)])
        #expect(handle.isVisible)
        let bound = WindowHandle(isVisible: false, onAttention: { sink.record(.requestAttention($0)) })
        bound.flash(true)
        bound.requestAttention(nil)
        #expect(!bound.isVisible)
        #expect(Array(sink.recorded.suffix(2)) == [.requestAttention(.informational), .requestAttention(nil)])
        #expect(LatchedWakeAction.classify(.requestAttention(.critical)) == .nonGpuShell)
        #expect(LatchedWakeAction.classify(.requestAttention(nil)) == .nonGpuShell)
    }

    @Test func transactionCarriesExplicitCancelAndDoesNotEscapeAnOverlay() {
        let rt = Runtime(state: 0, viewport: Vec2(200, 120)) { _, _ in el() }
        rt.update { _, tx in
            tx.requestAttention(.informational)
            tx.requestAttention(.critical)
        }
        #expect(rt.takeWindowAttentionRequest() == .init(.critical))
        #expect(rt.takeWindowAttentionRequest() == nil)
        rt.update { _, tx in
            tx.requestAttention(.critical)
            var other = Tx()
            other.requestAttention(nil)
            tx.merge(other)
        }
        #expect(rt.takeWindowAttentionRequest() == WindowAttentionRequest(nil))
        #expect(rt.takeWindowAttentionRequest() == nil)
        rt.nativeOverlay = true
        rt.update { _, tx in tx.requestAttention(.informational) }
        #expect(rt.takeWindowAttentionRequest() == nil)
    }
    #endif

    @Test @MainActor func requestsCancelOnlyTheirOwnPreviousTokenAndIgnoreZero() {
        let first = WindowUserAttention()
        let second = WindowUserAttention()
        var issued = [11, 22, 33, 0]
        var calls: [String] = []
        func apply(_ slot: WindowUserAttention, _ attention: Attention?) {
            slot.apply(attention, request: {
                calls.append($0 == .critical ? "critical" : "informational")
                return issued.removeFirst()
            }, cancel: { id in
                #expect(slot.active == nil)
                calls.append("cancel \(id)")
            })
        }
        apply(first, nil)
        apply(first, .critical)
        apply(second, .informational)
        #expect(first.active == 11)
        #expect(second.active == 22)
        apply(first, .informational)
        #expect(first.active == 33)
        apply(second, nil)
        apply(first, .critical)
        #expect(first.active == nil)
        apply(first, nil)
        #expect(calls == ["critical", "informational", "cancel 11", "informational",
                          "cancel 22", "cancel 33", "critical"])
    }

    @Test func windowsUsesBoundedAndPersistentTrayFlashes() {
        let brief = WindowAttentionRequest(.informational).windows
        let repeating = WindowAttentionRequest(.critical).windows
        let cancel = WindowAttentionRequest(nil).windows
        #expect(brief.flags == 2 && brief.count == 2)
        #expect(repeating.flags == 14 && repeating.count == 0)
        #expect(cancel.flags == 0 && cancel.count == 0)
    }
}
