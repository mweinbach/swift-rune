import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Secure snapshot auto-sizing and host measurement")
struct MaskedLayoutTests {
    private struct Model {
        var single: TextEdit
        var multi: TextEdit
        var label: String

        init(_ text: String) {
            single = TextEdit(text)
            multi = TextEdit(text + "\n" + text)
            label = text
        }
    }

    private final class Probe: TextMeasurer, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        var displays: [String] { lock.withLock { values } }

        func layout(_ request: TextMeasureRequest) -> MeasuredText? {
            lock.withLock { values.append(request.display) }
            return nil
        }
    }

    private static let long = "Wider secret • 0123456789"

    @Test func flexSiblingsAndCenteredLabelsUseMaskedWidths() throws {
        func make(_ secret: String) -> Runtime<Model> {
            Runtime(state: Model(secret), viewport: Vec2(460, 240), pixelScale: 1.5) { model, _ in
                let field = textInput(key: "pw", \Model.single).secure().singleLine().revealed(true)
                    .p(6).bg(.black).border(1, .white).outline(width: 1, offset: 2, color: .white)
                    .radius(6).clipRounded(6)
                let first: El<Model> = row().size(460, 80).gap(8).itemsStart()
                    .child(field)
                    .child(el().key("after").size(24, 24).bg(.white))
                    .child(text("Remaining row copy wraps here cleanly").key("copy").wrap(.wrap)
                        .grow(1).minW(0).bg(.white))
                let label: El<Model> = text(model.label).key("label").secure().revealed(true).p(4).bg(.white)
                return col().size(460, 240).pixelSnap(false)
                    .child(first)
                    .child(col().size(460, 60).itemsCenter().child(label))
                    .child(row().key("ancestor").secure().bg(.black)
                        .child(text(model.label).key("inherited").bg(.white))
                        .child(el().key("end").size(20, 20).bg(.white)))
            }
        }
        let short = make("x"), long = make(Self.long)
        let a = short.frameSnapshot(at: 0).snapshot
        let b = long.frameSnapshot(at: 0).snapshot
        a.checkBalanced()
        #expect(a == b)
        for key in ["pw", "label", "inherited"] {
            let run = try #require(a.textRuns(key).first)
            #expect(run.redacted && run.display == TextEdit.multilineSecureMask)
            #expect(try #require(short.element(byKey: key)).rect != long.element(byKey: key)?.rect)
        }
        #expect(a.fills().contains { $0.key == "after" })
        let before = try #require(long.element(byKey: "after")).rect
        #expect(before != short.element(byKey: "after")?.rect)
        let commits = long.viewCommitCount
        #expect(long.frameSnapshot(at: 0.02).snapshot == b)
        #expect(long.viewCommitCount == commits)
        _ = long.frame(at: 0.03)
        #expect(long.element(byKey: "after")?.rect == before)
        #expect(long.state.single.text == Self.long)
    }

    @Test func growthAndMultilineAreIsolatedFromLiveRowGeometry() throws {
        func make(_ text: String) -> Runtime<Model> {
            Runtime(state: Model(text), viewport: Vec2(360, 360), pixelScale: 2) { _, _ in
                let field = textInput(key: "field", \Model.multi).singleLine(false)
                    .secure().revealed(true).p(6).bg(.black).border(1, .white)
                return col().size(360, 360).child(
                    col().key("stack").wFull().gap(6).bg(.white).growth()
                        .child(col().key("row").wFull().bg(.black).clipY().itemsStart().child(field))
                        .child(el().key("below").wFull().h(24).bg(.white))
                )
            }
        }
        let short = make("x"), long = make("one\ntwo\nthree\nfour")
        let first = short.frameSnapshot(at: 0).snapshot
        let second = long.frameSnapshot(at: 0).snapshot
        #expect(first == second)
        #expect(first.fills().contains { $0.key == "below" })
        let shortBox = try #require(short.element(byKey: "below")).rect
        let longBox = try #require(long.element(byKey: "below")).rect
        #expect(shortBox[1] < longBox[1])
        let targets = long.flatNodes.map(\.targetRect)
        _ = long.frameSnapshot(at: 0.02)
        #expect(long.flatNodes.map(\.targetRect) == targets)
        _ = long.frame(at: 0.04)
        #expect(long.element(byKey: "below")?.rect == longBox)
    }

    @Test func maskProvenanceIsIndependentOfTheDisplayedString() throws {
        let probe = Probe()
        let system = TextSystem(config: FontConfig().measurer(probe))
        let secret = "•••"
        let rt = Runtime(state: Model(secret), viewport: Vec2(320, 220), pixelScale: 1,
                         textSystem: system) { state, _ in
            col().itemsStart()
                .child(text(state.label).key("text").secure().revealed(true).ellipsis().w(50))
                .child(textInput(key: "pw", \Model.single).singleLine().secure().revealed(true))
                .child(col().secure()
                    .child(text("literal private phrase").key("literal"))
                    .child(textInput(key: "inherited", \Model.multi).singleLine(false)))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        for key in ["text", "pw", "literal", "inherited"] {
            let run = try #require(snap.textRuns(key).first)
            #expect(run.display == TextEdit.multilineSecureMask)
            #expect(run.redacted)
        }
        rt.update(at: 0.01) { _, tx in tx.focus("pw") }
        _ = rt.frame(at: 0.02)
        _ = rt.keyDown(KeyEvent(key: .arrowLeft), at: 0.03)
        _ = rt.renderFrame(at: 0.04)
        _ = system.layoutKeyed(text: secret, style: TextStyle(), maxWidth: nil,
                               pixelScale: 1, emitGlyphs: false, keep: .secret)
        #expect(probe.displays.isEmpty)
        #expect(system.cachedLayoutCount == 0)
        #expect(system.cachedElisionCount == 0)
        #expect(rt.nodeTextLayouts.isEmpty)
        #expect(rt.element(byKey: "literal")?.text == nil)

        let hidden = Runtime(state: Model("a😀b"), viewport: Vec2(160, 60), pixelScale: 1,
                             textSystem: system) { _, _ in
            textInput(key: "hidden", \Model.single).singleLine().secure()
        }
        _ = hidden.frame(at: 0)
        #expect(probe.displays.contains(secret))
        #expect(!probe.displays.contains("a😀b"))
    }
}
