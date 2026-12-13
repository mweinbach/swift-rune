import Testing
@testable import Rune

@Suite("Typed, erased and chained press handlers")
struct PressHandlerTests {
    struct Counter { var entries: [String] = [] }
    struct Extra { var hits = 0 }
    static func first(_ state: inout Counter) { state.entries.append("first") }
    static func last(_ state: inout Counter, _ tx: inout Tx) {
        state.entries.append("last")
        tx.localOnly()
    }

    @Test func prebuiltHandleStoresIdentityAndReleasesItsPredecessor() {
        var button: El<Counter> = el()
        weak var previous: TxHandler?
        do {
            let handler = TxHandler(Self.first)
            previous = handler
            button.setOnPress(handler)
            #expect(button.handlers.onPress === handler)
            #expect(button.role == .button && button.focusable)
            #expect(button.handlers.onPress?.ptrEq(handler) == true)
        }
        #expect(previous != nil)
        let replacement = TxHandler(Self.last)
        button.setOnPress(replacement)
        #expect(button.handlers.onPress === replacement)
        #expect(previous == nil)
        let explicit: El<Counter> = el().role(.menuItem).onPress(replacement)
        #expect(explicit.handlers.onPress === replacement)
        #expect(explicit.role == .menuItem)
        let chained: El<Counter> = el().chainOnPress(replacement)
        #expect(chained.handlers.onPress === replacement)
        #expect(chained.role == .button && chained.focusable)
    }

    @Test func swiftClickAliasesThePrimarySlotAndCopyOnWriteSeparatesReplacements() {
        let original: El<Counter> = el().onPress(Self.first)
        var copy = original
        copy.handlers.onClick = Self.last
        var state = Counter()
        var tx = Tx()
        original.handlers.onClick?(&state, &tx)
        copy.handlers.onPress?.call(&state, &tx)
        #expect(state.entries == ["first", "last"])
        #expect(tx.staysLocal && !tx.liveOnlyRequested)
        copy.handlers.onClick = nil
        #expect(copy.handlers.onPress == nil)
        #expect(original.handlers.onClick != nil)
    }

    @Test func stackingReborrowsTheAppAndSecondaryStateInOrder() {
        let inc = TxHandler { (extra: inout Extra, tx: inout Tx) in
            extra.hits += 1
            tx.localOnly()
        }
        let button: El<Counter> = el()
            .onPress { (state: inout Counter, tx: inout Tx) in
                state.entries.append("begin")
                tx.liveOnly()
            }
            .chainOnPress(inc)
            .chainOnPress { state in state.entries.append("end") }
        var app = Counter(), extra = Extra(), tx = Tx()
        StateAccess.two(&app, &extra) { slots in
            button.handlers.onPress?.call(&slots, &tx)
        }
        #expect(app.entries == ["begin", "end"])
        #expect(extra.hits == 1)
        #expect(!tx.staysLocal && !tx.liveOnlyRequested)

        let optional = TxHandler.tryNew { (s: inout Extra, _: inout Tx) in s.hits += 2 }
        optional.call(&app, &tx)
        optional.call(&extra, &tx)
        #expect(extra.hits == 3)
        let erased = TxHandler.fromErased { slots, _ in
            slots.downcast(Extra.self) { $0.hits += 4 }
        }
        var shadow = Extra()
        StateAccess.two(&extra, &shadow) { slots in erased.call(&slots, &tx) }
        #expect(extra.hits == 7 && shadow.hits == 0)
    }

    @Test func checkedAccessWritesBackOnThrow() {
        enum Failure: Error { case expected }
        var state = 1
        do {
            try StateAccess.one(&state) { access in
                let missing: Int? = access.cast(String.self) { $0.count }
                #expect(missing == nil)
                try access.downcast(Int.self) { value in
                    value += 3
                    throw Failure.expected
                }
            }
            Issue.record("Expected a thrown callback")
        } catch { #expect(error is Failure) }
        #expect(state == 4)
    }

    @Test func localAndLiveFlagsAreMetAcrossEveryLayer() {
        let live = TxHandler.any { $0.liveOnly() }
        let local = TxHandler.any { $0.localOnly() }
        let normal = TxHandler.any { _ in }
        for (lhs, rhs, expectedLive, expectedLocal) in [
            (live, live, true, false), (local, local, false, true),
            (live, local, false, true), (local, live, false, true),
            (live, normal, false, false), (normal, local, false, false),
        ] {
            var state = 0, tx = Tx()
            let node: El<Int> = el().onBackgroundPress(lhs).chainOnPress(rhs)
            #expect(node.role == .group && !node.focusable && node.focusOptOut)
            node.handlers.onClick?(&state, &tx)
            #expect(tx.liveOnlyRequested == expectedLive)
            #expect(tx.localOnlyRequested == expectedLocal)
            #expect(tx.staysLocal == (expectedLive || expectedLocal))
            #expect(!Tx.took(false, &tx))
            #expect(!tx.staysLocal)
        }
    }
}
