import Testing
@testable import Rune
import RuneMotion

@Suite("Scroll layout diagnostics")
struct ScrollDiagnosticsTests {
    private func runtime(_ bad: Bool) -> Runtime<Bool> {
        Runtime(state: bad, viewport: Vec2(200, 160), pixelScale: 1) { followed, _ in
            var column: El<Bool> = col().key("root")
            for i in 0..<2 {
                var viewport: El<Bool> = col().key("viewport-\(i)").scrollY().size(150, 71)
                viewport = viewport.child(col().key("growth").growth().child(el().h(32)))
                if followed { viewport = viewport.child(el().h(12)) }
                column = column.child(viewport)
            }
            return column
        }
    }

    @Test func callerDeduplicatesRowsAndNestedScopesRestoreEarlierWarnings() {
        let app = runtime(true)
        _ = app.frame(at: 0)
        let layout = app.flatNodes.map(\.targetRect)
        LayoutDiagnostics.withIsolatedWarnings {
            for expected in [true, false] {
                var messages: [String] = []
                LayoutDiagnostics.checkCollapsedScrolls(nodes: app.flatNodes) { message in
                    messages.append(message)
                    #expect(LayoutDiagnostics.hasWarned(matching: "growth-sibling:"))
                }
                #if DEBUG
                #expect(messages.count == (expected ? 1 : 0))
                #expect(messages.allSatisfy { $0.contains("ScrollDiagnosticsTests.swift") })
                #else
                #expect(messages.count == (expected ? 2 : 0))
                #endif
                #expect(LayoutDiagnostics.hasWarned(matching: "viewport-0"))
            }
            LayoutDiagnostics.withIsolatedWarnings {
                #expect(!LayoutDiagnostics.hasWarned(matching: "growth-sibling:"))
                LayoutDiagnostics.checkCollapsedScrolls(nodes: app.flatNodes) { _ in }
                #expect(LayoutDiagnostics.hasWarned(matching: "growth-sibling:"))
                LayoutDiagnostics.resetWarnedSitesForTesting()
                #expect(!LayoutDiagnostics.hasWarned(matching: "growth-sibling:"))
            }
            #expect(LayoutDiagnostics.hasWarned(matching: "growth-sibling:"))
        }
        #expect(app.flatNodes.map(\.targetRect) == layout)
    }

    @Test func aCousinAfterTheViewportIsNotAGrowthSibling() {
        let app = runtime(false)
        _ = app.frame(at: 0)
        LayoutDiagnostics.withIsolatedWarnings {
            var messages: [String] = []
            LayoutDiagnostics.checkCollapsedScrolls(nodes: app.flatNodes) { messages.append($0) }
            #expect(messages.isEmpty)
        }
    }

    @Test func assigningAxesInPlaceUpdatesTheRegistration() {
        var viewport: El<Bool> = col().scrollY(stickBottom: true, file: "First", line: 5, column: 3)
        let old = viewport
        viewport.setScrollX(file: "Second", line: 6, column: 4)
        #expect(viewport.layout.scrollAxes == .horizontal && !viewport.layout.stickBottom)
        #expect(old.layout.scrollAxes == .vertical && old.layout.stickBottom)
        #if DEBUG
        #expect(old._cold?.scrollRegistration?.location == "First:5:3")
        #expect(viewport._cold?.scrollRegistration?.location == "Second:6:4")
        #endif
    }
}
