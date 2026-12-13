import Testing
@testable import Rune

@Suite("Retained text through view updates and relayout", .serialized)
struct TextLayoutRetentionTests {
    private struct Model {
        var phase = false
        var label = LiveText("base")
        var placeholder = ""
        var size: Float = 14
    }

    private func fixedLabel(_ placeholder: String) -> Runtime<Model> {
        Runtime(state: Model(placeholder: placeholder), viewport: Vec2(240, 90), pixelScale: 1) { state, _ in
            let label: El<Model> = text(state.placeholder).key("label")
                .font(TextStyle(size: state.size)).size(220, 40).liveText(state.label)
            return col().sizeFull().child(label)
                .child(el().key("color").size(20, 20).bg(state.phase ? .white : .black))
        }
    }

    private func box(_ rt: Runtime<Model>, _ key: String) throws -> TextLayoutBox {
        let id = try #require(rt.flatNodes.first { $0.key == key }?.nodeId)
        return try #require(rt.nodeTextLayouts[id]?.box)
    }

    @Test(arguments: ["", "M"])
    func unchangedLiveLabelsSurviveButAFontChangeBreaksReuse(_ placeholder: String) throws {
        let rt = fixedLabel(placeholder)
        _ = rt.frame(at: 0)
        rt.state.label.set("live value")
        _ = rt.frame(at: 0.01)
        let original = try box(rt, "label")
        #expect(original.authText == "live value")
        rt.update(at: 0.02) { model, _ in model.phase = true }
        _ = rt.frame(at: 0.03)
        let unchanged = try box(rt, "label")
        #expect(unchanged === original)
        #expect(rt.stats.shaped == 0)
        rt.update(at: 0.04) { model, _ in model.size = 20 }
        _ = rt.frame(at: 0.05)
        let resized = try box(rt, "label")
        #expect(resized.style.size == 20)
        #expect(resized !== original)
        #expect(resized.authText == "live value")
        rt.state.label.set("next value")
        rt.update(at: 0.06) { model, _ in model.phase = false }
        _ = rt.frame(at: 0.07)
        let changed = try box(rt, "label")
        #expect(changed.authText == "next value")
    }

    private func article(width: Float, scale: Float) -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(width, 500), pixelScale: scale) { state, _ in
            let article: El<Model> = memo("article", 0) {
                let line = "The red door was open, and swallows darted across the orchard. "
                let body: El<Model> = text(line + line).font(TextStyle(size: 13, wrap: .wrap))
                    .key("text").wFull()
                let cut: El<Model> = text(line).font(TextStyle(size: 13, wrap: .ellipsis))
                    .key("cut").wFull()
                return col().wFull().child(body).child(cut)
            }
            return col().sizeFull().child(article).child(el().size(16, 12).bg(state.phase ? .white : .black))
        }
    }

    @Test func unchangedMemoTextReusesItsMeasuredGeometryAcrossAnUpdate() throws {
        let rt = article(width: 220, scale: 1)
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.01)
        let original = try box(rt, "text").cachedGeometry
        rt.update(at: 0.02) { model, _ in model.phase.toggle() }
        _ = rt.frame(at: 0.03)
        let prior = try box(rt, "text").cachedGeometry
        #expect(original === prior)
        #expect(rt.stats.shaped == 0)
    }

    @Test func restResizeAndScaleMatchFreshText() throws {
        let rt = article(width: 260, scale: 1)
        _ = rt.frame(at: 0)
        rt.rest()
        for (step, proposal) in [(Float(144), Float(1)), (144, 2), (245, 2), (260, 1)].enumerated() {
            let (width, scale) = proposal
            let time = Double(step + 1)
            rt.setViewport(Vec2(width, 500), pixelScale: scale)
            _ = rt.frame(at: time)
            let fresh = article(width: width, scale: scale)
            _ = fresh.frame(at: 0)
            let retained = try box(rt, "text")
            let rebuilt = try box(fresh, "text")
            #expect(retained.shaped.lineCount == rebuilt.shaped.lineCount)
            #expect(retained.shaped.size == rebuilt.shaped.size)
            #expect(retained.pixelScale == rebuilt.pixelScale)
            #expect(retained.shapeKey == rebuilt.shapeKey)
            for key in ["text", "cut"] {
                #expect(rt.element(byKey: key)?.rect == fresh.element(byKey: key)?.rect)
            }
        }
    }

    @Test func aSecureFieldDoesNotReuseAnExposedLayout() throws {
        struct State {
            var edit = TextEdit("secret content")
        }
        let rt = Runtime(state: State(), viewport: Vec2(240, 40), pixelScale: 1) { _, _ in
            textInput(key: "editor", \State.edit).sizeFull()
        }
        _ = rt.frame(at: 0)
        let id = try #require(rt.flatNodes.first { $0.key == "editor" }?.nodeId)
        #expect(rt.nodeTextLayouts[id]?.box.authText == "secret content")
        rt.update(at: 0.01) { model, _ in model.edit.isSecure = true }
        _ = rt.frame(at: 0.02)
        #expect(rt.nodeTextLayouts[id] == nil)
        rt.update(at: 0.03) { model, _ in model.edit.insert("!") }
        _ = rt.frame(at: 0.04)
        #expect(rt.nodeTextLayouts[id] == nil)
        #expect(!rt.accessibilityJSON().contains("secret content"))
    }
}
