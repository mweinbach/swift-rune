// examples/react-port/tests/port.rs
import Foundation
import Testing
import Rune
@testable import RuneReactPort

@Suite("Inbox migration example")
struct InboxTests {
    private final class Driver {
        typealias Row = [String: Any]
        let rt: Runtime<InboxState>
        var time = 0.0

        init(ready: Bool = true) {
            let app = RuneReactPortApp.makeApp(delay: .zero)
            rt = ready ? app.headlessRuntimeWithOnReady() : app.headlessRuntime()
            rt.nativeHelp = true
            rt.verifyMemos(.STRICT)
            _ = rt.frame(at: 0)
        }
        func frame() {
            time += 1.0 / 60.0
            _ = rt.frame(at: time)
        }
        func waitForLoad() {
            let started = ContinuousClock.now
            while rt.state.load == .loading && started.duration(to: .now) < .seconds(5) {
                #if !os(WASI)
                Thread.sleep(forTimeInterval: 0.005)
                #endif
                frame()
            }
        }
        func click(_ key: String) throws {
            try rt.tryClick(key)
            time = rt.currentTime
        }
        func key(_ key: Key) {
            _ = rt.keyDown(KeyEvent(key: key), at: time + 0.001)
            frame()
        }
        func type(_ text: String) { for c in text { key(.text(String(c))) } }

        func find(_ predicate: (Row) -> Bool) throws -> Row? {
            let raw = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON().utf8))
            func search(_ node: Row) -> Row? {
                if predicate(node) { return node }
                for child in (node["children"] as? [Row]) ?? [] {
                    if let result = search(child) { return result }
                }
                return nil
            }
            return search(try #require(raw as? Row))
        }

        func node(_ key: String) throws -> Row? { try find { $0["key"] as? String == key } }
        func states(_ key: String) throws -> Set<String> {
            let row = try #require(try node(key), "Missing \(key) in accessibility tree")
            return Set(row["states"] as? [String] ?? [])
        }
    }

    @Test func loadFilterMoveDeleteAndCreate() throws {
        let d = Driver(), rt = d.rt
        #expect(try d.node("loading") != nil)
        d.waitForLoad()
        #expect(try d.node("item-1") != nil)
        #expect(try d.node("item-4") != nil)
        #expect(try d.node("reload")?["name"] as? String == "Reload inbox")
        #expect(rt.helpRegions().contains { $0.text == "Reload inbox" })

        try d.click("filter")
        d.type("audit")
        #expect(try d.node("item-3") != nil)
        #expect(try d.node("item-1") == nil)
        try d.click("clear-filter")
        #expect(try d.node("item-1") != nil)
        rt.update { _, tx in tx.focus("item-1", ring: true) }
        d.frame()
        d.key(.arrowDown)
        #expect(try d.states("item-2").isSuperset(of: ["focused", "selected"]))
        try d.click("delete-item")
        #expect(try d.node("item-2") == nil)
        #expect(try d.states("item-3").isSuperset(of: ["focused", "selected"]))

        try d.click("new-item")
        #expect(try d.states("new-item-dialog").contains("modal"))
        try d.click("modal-submit")
        #expect(try d.states("draft-title").contains("invalid"))
        #expect(try d.node("draft-title")?["description"] as? String == "Title is required")
        let announcer = try d.find { node in
            node["role"] as? String == "status" &&
            (node["name"] as? String)?.contains("Title is required") == true
        }
        #expect((announcer?["states"] as? [String])?.contains("live-assertive") == true)
        d.key(.escape)
        #expect(try d.node("new-item-dialog") == nil)
        #expect(try d.states("new-item").contains("focused"))
        try d.click("new-item")
        d.type("Ship migration guide")
        try d.click("modal-submit")
        #expect(try d.node("new-item-dialog") == nil)
        #expect(try d.states("item-5").isSuperset(of: ["focused", "selected"]))
        #expect(rt.state.selectedItem?.title == "Ship migration guide")
        #expect(rt.duplicateKeys.isEmpty)
        #expect(rt.staleMemoReuses().isEmpty)
    }

    @Test func loadFailureAndRetry() throws {
        let d = Driver(ready: false)
        d.rt.update { s, _ in
            s.failNextLoad = true
            s.beginLoad()
        }
        d.waitForLoad()
        #expect(try d.node("load-error")?["role"] as? String == "alert")
        try d.click("retry-load")
        d.waitForLoad()
        #expect(try d.node("item-1") != nil)
        #expect(d.rt.duplicateKeys.isEmpty)
        #expect(d.rt.staleMemoReuses().isEmpty)
    }
}
