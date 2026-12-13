import Testing
@testable import Rune
import RuneMotion

@Suite("Incremental mounted input handlers")
struct MountedInputIndexTests {
    struct Model {
        var stage = 0
        var presses: [String] = []
        var physical: [String] = []
        var escaped: [String] = []
        var clicks: [String] = []
    }

    private func content(_ name: String) -> El<Model> {
        let target: El<Model> = el().key("target-\(name)").size(83, 14)
            .onClick { $0.clicks.append(name) }
            .defaultButton()
            .onKeyUp { _, _, _ in false }
            .onAnyPress { state, _, _, _ in state.presses.append(name) }
            .onPhysicalInput { state, _, _ in state.physical.append(name); return false }
            .onEscape { state, _ in state.escaped.append(name) }
        let handler: El<Model> = el().key("layer-\(name)").size(54, 10)
            .keyLayer { _, _, _ in false }.keyLayerUp { _, _, _ in false }
        return col().key(name).child(el().size(20, 3)).child(target).child(handler)
    }

    private func makeRuntime() -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(185, 155), pixelScale: 1) { state, _ in
            var view: El<Model> = col().key("root")
            if state.stage == 2 || state.stage == 3 {
                view = view.child(el().key("prefix").size(4, 1))
            }
            let names = state.stage == 4 ? [] : (state.stage == 2 ? ["b", "a"] : ["a", "b"])
            for key in names {
                let child = memo("owner-\(key)", deps: 0) { content(key) }
                view = view.child(child.inert(state.stage == 3 && key == "a"))
            }
            return view
        }
    }

    private func checkFresh(_ app: Runtime<Model>) {
        let flags = app.layoutObservers.input
        let nodes = app.flatNodes
        let all = Array(nodes.indices)
        #expect(flags.keyLayers == all.filter { nodes[$0].el.handlers.keyLayer != nil || nodes[$0].el.handlers.keyLayerUp != nil })
        #expect(flags.keyUps == all.filter { nodes[$0].el.handlers.onKeyUp != nil || nodes[$0].el.handlers.keyLayerUp != nil })
        #expect(flags.defaultButtons == all.filter { nodes[$0].el.isDefaultButton && nodes[$0].el.handlers.hasPress })
        #expect(flags.escape == all.filter { nodes[$0].el.handlers.onEscape != nil })
        #expect(flags.anyPress == all.filter { nodes[$0].el.handlers.onAnyPress != nil })
        #expect(flags.physical == all.filter { nodes[$0].el.handlers.onPhysicalInput != nil })
        #expect(app.layoutObservers.authored.map(\.bits) == nodes.map { LayoutObserverTraits($0.el).bits })
        let registered = nodes.indices.filter { LayoutObserverTraits(nodes[$0].el).bits != 0 }
        #expect(app.layoutObservers.registered == registered)
        #expect(app.wantsKeyUp == (!flags.keyUps.isEmpty || app.needsCommit))
        if !flags.keyLayers.isEmpty {
            #expect(flags.retainedBytes > 0)
        }
    }

    @Test func reorderingRemovalAndRestMatchFullScans() {
        let app = makeRuntime()
        var carried = 0
        for stage in [0, 1, 2, 3, 4, 0] {
            let clock = Double(app.commitCount + 1)
            app.update(at: clock) { state, _ in state.stage = stage }
            _ = app.frame(at: clock)
            checkFresh(app)
            carried += app.layoutObservers.input.carried
            let order: [String] = switch stage {
            case 2: ["b", "a"]
            case 3: ["b"]
            case 4: []
            default: ["a", "b"]
            }
            #expect(app.activeKeyLayer().flatMap { app.flatNodes[$0].key } == order.last.map { "layer-\($0)" })
            let start = app.state.presses.count
            app.pressDownDispatchAnyPressObservers(at: .zero, button: .primary, mods: .none, at: clock)
            #expect(Array(app.state.presses.dropFirst(start)) == order)
            if stage == 4 {
                app.rest(at: clock)
                checkFresh(app)
                #expect(app.layoutObservers.input.retainedBytes == 0)
            }
        }
        #expect(carried > 0)
    }

    @Test func transientNodesDoNotUseIndicesFromAnotherBuffer() {
        let app = makeRuntime()
        _ = app.frame(at: 0)
        let former = app.flatNodes
        let count = former.count
        #expect(app.inputCandidates(\.keyLayers).stored != nil)
        app.flatNodes.swapAt(0, count - 1)
        #expect(app.inputCandidates(\.keyLayers).stored == nil)
        #expect(Array(app.inputCandidates(\.keyLayers)) == Array(0..<count))
        app.flatNodes.removeAll()
        #expect(app.activeKeyLayer() == nil)
        #expect(!app.wantsKeyUp)
        app.flatNodes = former
        #expect(Array(app.inputCandidates(\.keyLayers)) == app.layoutObservers.input.keyLayers)
    }

    @Test func shiftedCarriedSlicesDiscardOldPrefixAndExitingTail() {
        var previous = MountedInputIndex()
        for index in 0..<41 {
            var element: El<Int> = el()
            if index.isMultiple(of: 2) { element = element.onClick { _ in }.defaultButton() }
            if index.isMultiple(of: 3) { element = element.keyLayer { _, _, _ in false } }
            if index.isMultiple(of: 5) { element = element.onAnyPress { _, _, _, _ in } }
            if index.isMultiple(of: 7) { element = element.onEscape { _, _ in } }
            previous.record(element, at: index)
        }
        var next = MountedInputIndex()
        next.carry(from: previous, range: 21..<29, to: 1)
        next.carry(from: previous, range: 0..<13, to: 11)
        #expect(next.carried == 21)
        #expect(next.keyLayers == [1, 4, 7, 11, 14, 17, 20, 23])
        #expect(next.defaultButtons == [2, 4, 6, 8, 11, 13, 15, 17, 19, 21, 23])
        #expect(next.escape == [1, 8, 11, 18])
        #expect(next.anyPress == [5, 11, 16, 21])
    }
}
