import Testing
import RuneMotion
@testable import Rune

@Suite struct RewindPrivacyTransitionTests {
    struct Model {
        var secure = false
        var leaving = false
        var field = TextEdit("initial field")
    }

    @Test func secureAncestorIncludesMemoizedAndDepartingChildren() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(260, 160), pixelScale: 1) { state, _ in
            let memoLeaf: El<Model> = memo("inside", deps: 1) {
                col().size(40, 20)
                    .child(el().key("memo-key").size(40, 20).fill(Color.white).traceName("memo-secret"))
            }
            var vault: El<Model> = col().size(200, 80).key("vault").secure(state.secure).child(memoLeaf)
            if !state.leaving {
                vault = vault.child(col().key("fading").size(50, 24).transition(.opacity)
                    .child(el().key("hidden").size(40, 16).traceName("leaving-secret").fill(Color.white)))
            }
            return col().sizeFull().child(el().key("public").size(40, 22).fill(Color.white)).child(vault)
        }
        let recorder = RewindRecorder()
        rt.rewindRecorder = recorder
        _ = rt.frame(at: 0)
        let before = recorder.snapshotClip()
        #expect(!rt.hasSecureNodes)
        #expect(before.names.contains("memo-secret") && before.names.contains("leaving-secret"))
        rt.update(at: 0.1) { state, _ in state.secure = true; state.leaving = true }
        _ = rt.frame(at: 0.1)
        #expect(rt.hasSecureNodes)
        let memoRoot = try #require(rt.flatNodes.firstIndex { $0.key == "inside" })
        #expect(rt.secureInspectionNode(memoRoot))
        let memoIndex = try #require(rt.flatNodes.firstIndex { $0.key == "memo-key" })
        #expect(rt.secureInspectionNode(memoIndex))
        #expect(rt.exitingSnapshots.values.contains { $0.key == "fading" && $0.isInSecureSubtree })
        let during = recorder.snapshotClip()
        #expect(during.names.contains("public"))
        #expect(during.names.allSatisfy { !$0.contains("secret") && $0 != "vault" })
        rt.update(at: 0.2) { state, _ in state.secure = false }
        for tick in 1...90 { _ = rt.frame(at: 0.2 + Double(tick) / 60) }
        #expect(!rt.hasSecureNodes)
    }

    @Test func focusSyncProtectsTheMountedInputBeforeItsNextCommit() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 80)) { _, _ in
            textInput(key: "field", \Model.field).size(200, 40)
        }
        rt.rewindRecorder = RewindRecorder()
        _ = rt.frame(at: 0)
        #expect(!rt.hasSecureNodes)
        let i = try #require(rt.flatNodes.firstIndex { $0.key == "field" })
        rt.state.field.isSecure = true
        rt.setFocus(path: rt.flatNodes[i].path, keyboard: true, at: 0.01)
        #expect(rt.hasSecureNodes && rt.secureInspectionNode(i))
        rt.captureRewindFrame(at: 0.02)
        let names = try #require(rt.rewindRecorder?.snapshotClip().names)
        #expect(!names.contains("field"))
    }

    @Test func secureInputProtectsPortalsMountedBeforeIt() throws {
        var state = Model()
        state.field.isSecure = true
        let rt = Runtime(state: state, viewport: Vec2(320, 200)) { _, _ in
            let panel: El<Model> = col().key("panel").size(100, 40)
                .child(text("private").key("private-label").traceName("portal-secret"))
            return col().child(el().key("host").size(120, 40).overlayTarget("overlay"))
                .child(textInput(key: "field", \Model.field).size(200, 40).portal("overlay", panel))
        }
        rt.rewindRecorder = RewindRecorder()
        _ = rt.frame(at: 0)
        let i = try #require(rt.flatNodes.firstIndex { $0.key == "private-label" })
        #expect(rt.secureInspectionNode(i))
        let names = try #require(rt.rewindRecorder?.snapshotClip().names)
        #expect(!names.contains("portal-secret"))
    }

    @Test func confidentialityFollowsDepartingPortalsAcrossBothParentEdges() throws {
        for focusChange in [false, true] {
            let rt = Runtime(state: Model(), viewport: Vec2(320, 200)) { model, _ in
                let popup: El<Model> = col().key("departing-panel").size(90, 32).transition(.opacity)
                    .child(text("leaving").key("portal-child").traceName("departing-secret")
                        .size(80, 20).transition(.opacity))
                var owner = textInput(key: "field", \Model.field).size(120, 40).transition(.opacity)
                if !model.leaving { owner = owner.portal("overlay", popup) }
                var vault: El<Model> = col().key("vault").size(150, 80).secure(model.secure)
                if !model.leaving || focusChange { vault = vault.child(owner) }
                return col()
                    .child(el().key("host").traceName("public-host").size(120, 40).overlayTarget("overlay"))
                    .child(vault)
            }
            let recorder = RewindRecorder()
            rt.rewindRecorder = recorder
            _ = rt.frame(at: 0)
            try #require(recorder.snapshotClip().names.contains("departing-secret"))
            // First cover a disappearing owner inside a newly secure branch.
            // Then protect a surviving owner before its next view commit.
            rt.update(at: 0.1) { state, _ in
                state.secure = !focusChange
                state.leaving = true
            }
            _ = rt.frame(at: 0.1)
            if focusChange {
                let input = try #require(rt.flatNodes.first { $0.key == "field" })
                rt.state.field.isSecure = true
                rt.setFocus(path: input.path, keyboard: true, at: 0.11)
                rt.captureRewindFrame(at: 0.11)
            }
            let panel = try #require(rt.exitingSnapshots.values.first { $0.key == "departing-panel" })
            let label = try #require(rt.exitingSnapshots.values.first { $0.key == "portal-child" })
            #expect(panel.isInSecureSubtree && label.isInSecureSubtree)
            let after = recorder.snapshotClip()
            #expect(after.names.contains("public-host"))
            #expect(!after.names.contains("departing-secret"))
        }
    }

    @Test func exitPruneOwnsExactlyOneApplyInterval() throws {
        let rt = Runtime(state: true, viewport: Vec2(200, 120)) { present, _ in
            var root: El<Bool> = col().key("root").sizeFull()
            if present { root = root.child(el().key("box").size(80, 24).transition(.opacity)) }
            return root
        }
        var apply: [StageBoundary] = []
        let observer = HostObservability(.init(onFrameStage: { event in
            if event.stage == .apply { apply.append(event.boundary) }
        }))
        func draw(_ tick: UInt64) {
            apply.removeAll()
            observer.withScopedStages(seq: tick) { _ = rt.frame(at: Double(tick) / 60) }
        }
        draw(0)
        draw(1)
        #expect(apply.isEmpty)
        rt.update(at: 2.0 / 60) { present, _ in present = false }
        draw(2)
        let exit = try #require(rt.exitingSnapshots.first { $0.value.key == "box" }?.key)
        for tick in 3...182 {
            draw(UInt64(tick))
            if rt.exitingSnapshots[exit] == nil {
                #expect(apply == [.begin, .end])
                draw(UInt64(tick + 1))
                #expect(apply.isEmpty)
                return
            }
        }
        Issue.record("Opacity transition retained its snapshot after three seconds")
    }

    @Test func taggedStringsEvaluateOnlyFirstEligibleDynamicName() {
        var tape = RewindTape()
        let q: RewindTape.Quantized = (0, 0, 4, 4, 1000)
        let label = String(repeating: "e\u{301}", count: 120)
        var calls = 0
        for k in 0...1 {
            tape.begin(at: Double(k), viewport: Vec2(4, 4))
            tape.sampleTaggedString(nodeID: 4, q: q, secure: false, staticName: nil) {
                calls += 1
                return label
            }
            tape.sampleTaggedString(nodeID: 5, q: q, secure: false, staticName: "fixed") {
                calls += 1
                return label
            }
            tape.end()
        }
        #expect(calls == 1 && tape.nameHeapBytes == label.utf8.count)
        #expect(tape.names[0].utf8.elementsEqual(label.utf8))
        tape.scrubNodeName(4)
        #expect(tape.nameHeapBytes == 0 && tape.names == ["", "fixed"])
        let omitted = tape.omittedDynamicNames
        tape.scrubNodeName(4)
        #expect(tape.gaugeBytes == tape.heapBytes && tape.omittedDynamicNames == omitted)
    }
}
