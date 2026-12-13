import Testing
@testable import Rune
#if canImport(Dispatch) && !os(WASI)
import Dispatch
#endif

@Suite("Process-wide desktop application identity")
struct AppIdSlotTests {
    @Test func literalAndOwnedDefaultsAreSetOnce() {
        let first = AppIdSlot()
        #expect(first.id == nil)
        first.register("dev.example.static")
        first.register("dev.example.other")
        #expect(first.id == "dev.example.static")

        let owned = AppIdSlot()
        let suffix = "dev"
        owned.register("dev.example.app-\(suffix)")
        owned.register("ignored")
        #expect(owned.id == "dev.example.app-dev")
    }

    @Test func storesSubstringAfterItsBackingScopeAndSkipsLaterConversion() {
        let slot = AppIdSlot()
        var conversions = 0
        func own<S: StringProtocol>(_ source: S) -> String {
            conversions += 1
            return String(source)
        }
        do {
            let local = "dev.example.local:extra"
            slot.register(own(local.prefix { $0 != ":" }))
        }
        slot.register(own("ignored"))
        #expect(slot.id == "dev.example.local")
        #expect(conversions == 1)
        slot.replace(with: nil)
        #expect(slot.id == nil)
        slot.replace(with: "custom.host")
        slot.register(own("ignored"))
        #expect(slot.id == "custom.host")
        #expect(conversions == 1)
    }

    @Test func publicRegistrationSupportsOwnedStringsAndSlices() {
        // Keep the process slot untouched so concurrently running app fixtures
        // do not inherit a test default.
        let _: (String) -> Void = setAppId
        let _: (Substring) -> Void = setAppId
        let app = App(state: ()) { _, _ in el() }.appId(" dev.example.window \n")
        #expect(app.appIdValue == "dev.example.window")
        #expect(app.appId("   ").appIdValue == nil)
        #expect(effectiveAppId(window: app.appIdValue, process: "dev.example.process") == "dev.example.window")
        #expect(effectiveAppId(window: "\n", process: "dev.example.process") == "dev.example.process")
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func racingCallersShareOneInitializedValue() {
        let slot = AppIdSlot()
        DispatchQueue.concurrentPerform(iterations: 32) { caller in
            slot.register("dev.example.worker-\(caller)")
        }
        let first = slot.id
        #expect((0..<32).contains { "dev.example.worker-\($0)" == first })
        slot.register("late")
        #expect(slot.id == first)
    }
    #endif
}
