import Testing
@testable import Rune

@Suite("Static HTML window sizing and inert layout")
struct StaticHTMLWindowTests {
    @Test func windowRootSizesPercentageChildrenAndPageStaysFlexible() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(960, 720)) { _, _ in
            row().wFull().child(col().grow().hFull())
        }
        ToolingHTML.settle(runtime)
        let nodes = runtime.exportHTMLNodes()
        #expect(nodes.first?.decls.contains(.init("height", "720px")) == true)
        #expect(nodes.last?.decls.contains(.init("height", "100%")) == true)
        runtime.fitHeight = true
        #expect(runtime.exportHTMLNodes().first?.decls.contains { $0.property == "height" } == false)
        runtime.fitHeight = false
        runtime.setPageMode()
        #expect(runtime.exportHTMLNodes().first?.decls.contains { $0.property == "height" } == false)
    }

    @Test func boundedHeightUsesViewport() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(800, 640)) { _, _ in
            col().wFull().hFrac(0.5).minH(100).maxHFrac(0.75)
        }
        ToolingHTML.settle(runtime)
        let root = try #require(runtime.exportHTMLNodes().first)
        #expect(root.decls.contains(.init("height", "320px")))
        #expect(root.decls.contains(.init("min-height", "100px")))
        #expect(root.decls.contains(.init("max-height", "480px")))
    }

    @Test func onlyLayoutSpacersSurviveInertSubtrees() {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(800, 640)) { _, _ in
            row().sizeFull()
                .child(el().w(140).hFull().inert().testId("private-id"))
                .child(row().grow().inert().child(el().size(40, 20)))
                .child(el().size(0, 0).m(5).inert())
                .child(el().size(0, 0).inert())
                .child(el().absolute(x: 0, y: 0).size(120, 40).inert())
                .child(el().size(100, 20).inert().child(text("private content")))
                .child(el().size(40, 40).htmlRole("button").inert())
                .child(el().size(40, 40).inert().secure())
                .child(el().key("hidden-inert").size(100, 20).hidden().inert())
                .child(el().key("zero-opacity-inert").size(100, 20).opacity(0).inert())
                .child(col().key("hidden-branch").hidden().child(text("private hidden text")))
                .child(text("Visible"))
        }
        ToolingHTML.settle(runtime)
        let nodes = runtime.exportHTMLNodes()
        let spacers = nodes.filter { $0.attrs == " aria-hidden=\"true\"" }
        #expect(!nodes.contains { $0.path.contains("hidden-") || $0.path.hasSuffix("zero-opacity-inert") })
        #expect(spacers.count == 4)
        #expect(spacers.allSatisfy { $0.inner.isEmpty && $0.decls.contains(.init("pointer-events", "none")) })
        #expect(spacers.first?.decls.contains(.init("width", "140px")) == true)
        #expect(spacers.contains { $0.depth == 2 && $0.decls.contains(.init("width", "40px")) })
        let (body, _) = HTMLPageExporter.page([(800, nodes)])
        #expect(body.contains("Visible"))
        #expect(!body.contains("private"))
    }
}
