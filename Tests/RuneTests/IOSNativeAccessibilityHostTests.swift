#if os(iOS) && canImport(UIKit)
import UIKit
import Testing
@testable import Rune

@MainActor
@Suite("UIKit accessibility host", .serialized)
struct IOSNativeAccessibilityHostTests {
    private struct State {
        var clicks = 0
        var previous = false
    }

    private func app() -> Runtime<State> {
        let runtime = Runtime(state: State(), viewport: Vec2(300, 200)) { state, _ in
            col().size(300, 200)
                .child(el().key("send").role(.button).label("Send \(state.clicks)").size(80, 30)
                    .onClick { $0.clicks += 1 }
                    .a11yAction("previous", label: "Previous") { model, _ in model.previous = true })
                .child(col().key("table").role(.table).rowCount(2).columnCount(1)
                    .child(row().role(.row).rowIndex(1)
                        .child(text("Time").key("heading").role(.columnHeader).columnIndex(1)))
                    .child(row().role(.row).rowIndex(2)
                        .child(text("12").key("time").role(.cell).columnIndex(1))))
        }
        runtime.frame(at: 0)
        return runtime
    }

    @Test func hierarchyPreservesTableNavigationActionsAndMountedIdentity() throws {
        let rt = app()
        let view = UIView()
        let host = IOSAccessibilityHost(runtime: rt, container: view)
        host.clock = { 0 }
        host.adapter.exportsHierarchy = true
        let root = try #require(host.accessibilityElements().first as? RuneUIAccessibilityElement)
        let send = try #require(root.accessibilityElement(at: 0) as? RuneUIAccessibilityElement)
        let table = try #require(root.accessibilityElement(at: 1) as? RuneUIAccessibilityElement)
        #expect(table.accessibilityContainerType == .dataTable)
        #expect(table.accessibilityRowCount() == 2)
        #expect(table.accessibilityColumnCount() == 1)
        #expect(table.accessibilityDataTableCellElement(forRow: 1, column: 0) != nil)
        #expect(send.accessibilityLabel == "Send 0")
        #expect(send.accessibilityCustomActions?.first?.name == "Previous")
        #expect(send.accessibilityActivate())
        #expect(rt.state.clicks == 0)
        #expect(host.receive())
        rt.frame(at: 1)
        host.syncOnFrame()
        let next = try #require(host.accessibilityElements().first as? RuneUIAccessibilityElement)
        #expect(next === root)
        #expect(next.accessibilityElement(at: 0) as? RuneUIAccessibilityElement === send)
        #expect(send.accessibilityLabel == "Send 1")
        host.deactivate()
        #expect(!send.accessibilityActivate())
        #expect(send.accessibilityContainer == nil)
        #expect(!rt.accessibilityActivity.active)
    }

    @Test func oldFlatElementCannotActAfterTheHostReactivates() throws {
        let rt = app()
        let view = UIView()
        let host = IOSAccessibilityHost(runtime: rt, container: view)
        func button() throws -> RuneIOSAccessibilityElement {
            let items = host.accessibilityElements().compactMap { $0 as? RuneIOSAccessibilityElement }
            return try #require(items.first { $0.accessibilityIdentifier == "send" })
        }
        let first = try button()
        host.deactivate()
        let second = try button()
        #expect(first !== second)
        #expect(!first.accessibilityActivate())
        #expect(second.accessibilityActivate())
        #expect(host.receive())
        #expect(rt.state.clicks == 1)
    }
}
#endif
