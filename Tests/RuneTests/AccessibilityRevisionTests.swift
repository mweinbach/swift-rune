import Testing
@testable import Rune

@Suite("Accessibility publication and action lifetime")
@MainActor
struct AccessibilityRevisionTests {
    private struct Model {
        var label = "Copy"
        var present = true
        var disabled = false
        var hidden = false
        var occluded = false
        var canPress = true
        var clicks = 0
        var proxyEvents: [AccessibilityAction] = []
    }

    private func makeRuntime() -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(260, 140)) { model, _ in
            var root: El<Model> = col().onA11yAction { model, _, action, _ in
                model.proxyEvents.append(action)
                return true
            }
            if model.present {
                var button: El<Model> = el().key("copy").role(.button).label(model.label).size(60, 30)
                    .disabled(model.disabled).onClick { $0.clicks += 1 }
                if model.hidden { button = button.a11yHidden() }
                root = root.child(button)
            }
            root = root.child(el().role(.tab).key("proxy").size(60, 20)
                .a11yActions(model.canPress ? [.click, .focus] : [.focus]))
            if model.occluded {
                root = root.child(col().key("dialog").role(.dialog).modalTrap().size(100, 70))
            }
            return root
        }
    }

    @Test func revisionAdvancesOnlyWhenPublishedAndNeverResets() throws {
        let rt = makeRuntime()
        rt.frame(at: 0)
        let link = AccessibilityLink()
        #expect(link.publishedRevision == .none)
        #expect(throws: SemanticActionRejection.inactiveTree) {
            _ = try rt.checkSemanticAction("copy", fence: .generation(.none))
        }
        link.activate()
        _ = link.receive(runtime: rt)
        #expect(throws: SemanticActionRejection.resetPending) {
            _ = try rt.checkSemanticAction("copy", fence: .generation(.none))
        }
        let first = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        #expect(first.isFullTree)
        #expect(first.revision.rawValue == 1)
        #expect(first.revision == link.publishedRevision)
        #expect(link.service(runtime: rt, windowTitle: "Demo") == nil)
        for invalid in [SemanticRevision.none, .init(rawValue: 2)] {
            #expect(throws: SemanticActionRejection.staleRevision(requested: invalid, current: first.revision)) {
                _ = try rt.checkSemanticAction("copy", fence: .generation(invalid))
            }
        }

        link.deactivate()
        _ = link.receive(runtime: rt)
        #expect(link.publishedRevision == .none)
        #expect(!rt.accessibilityActivity.active)
        link.activate()
        let second = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        #expect(second.isFullTree && second.revision > first.revision)
        let replacement = AccessibilityLink()
        replacement.activate()
        let third = try #require(replacement.service(runtime: rt, windowTitle: "Demo"))
        #expect(third.isFullTree && third.revision > second.revision)
        #expect(throws: SemanticActionRejection.staleRevision(requested: second.revision, current: third.revision)) {
            _ = try rt.checkSemanticAction("copy", fence: .generation(second.revision))
        }
        replacement.activate()
        let fourth = try #require(replacement.service(runtime: rt, windowTitle: "Demo"))
        #expect(fourth.isFullTree && fourth.revision > third.revision)
    }

    @Test func relabelAndMovementKeepLiveRequestsAndRepeatedActions() throws {
        let rt = makeRuntime()
        rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        link.enqueueAction(nodeID: "copy", action: .press)
        let first = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        #expect(!rt.hasPendingActions)
        link.enqueueAction(nodeID: "copy", action: .press)
        rt.update(at: 0.1) { s, _ in s.label = "Copy code" }
        rt.frame(at: 0.1)
        let refreshed = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        #expect(refreshed.revision > first.revision && !refreshed.isFullTree)
        #expect(rt.state.clicks == 0)
        link.enqueueAction(nodeID: "copy", action: .press, revision: first.revision)
        #expect(link.receive(runtime: rt))
        #expect(rt.hasPendingInput)
        rt.frame(at: 0.2)
        #expect(rt.state.clicks == 2)
        #expect(rt.state.proxyEvents.isEmpty)
        #expect(!rt.hasPendingInput)
    }

    @Test func deactivationAndSameTurnReactivationExpireBothQueues() throws {
        let rt = makeRuntime()
        rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        for receive in [false, true] {
            let revision = link.publishedRevision
            link.enqueueAction(nodeID: "copy", action: .press)
            link.enqueueAction(nodeID: "proxy", action: .focus)
            if receive { #expect(link.receive(runtime: rt)) }
            link.deactivate()
            link.activate()
            #expect(!link.receive(runtime: rt))
            let fresh = try #require(link.service(runtime: rt, windowTitle: "Demo"))
            #expect(fresh.revision > revision)
            link.enqueueAction(nodeID: "copy", action: .press, revision: revision)
            #expect(!link.receive(runtime: rt))
            rt.frame(at: 0.1)
        }
        #expect(rt.state.clicks == 0)
        #expect(rt.state.proxyEvents.isEmpty)
        link.enqueueAction(nodeID: "proxy", action: .click)
        #expect(link.receive(runtime: rt))
        rt.frame(at: 0.2)
        #expect(rt.state.proxyEvents == [.press])
    }

    @Test func unmountedDisabledHiddenAndOccludedNodesRejectActions() throws {
        for condition in 0..<5 {
            let rt = makeRuntime()
            rt.frame(at: 0)
            let link = AccessibilityLink()
            link.activate()
            _ = try #require(link.service(runtime: rt, windowTitle: "Demo"))
            let target = condition == 4 ? "proxy" : "copy"
            link.enqueueAction(nodeID: target, action: .press)
            rt.update(at: 0.1) { state, _ in
                switch condition {
                case 0: state.present = false
                case 1: state.disabled = true
                case 2: state.hidden = true
                case 3: state.occluded = true
                default: state.canPress = false
                }
            }
            rt.frame(at: 0.1)
            #expect(!link.receive(runtime: rt))
            _ = link.service(runtime: rt, windowTitle: "Demo")
            link.enqueueAction(nodeID: target, action: .click)
            #expect(!link.receive(runtime: rt))
            rt.frame(at: 0.2)
            #expect(rt.state.clicks == 0)
            #expect(rt.state.proxyEvents.isEmpty)
        }
    }

    @Test func observingActivationRequiresACommittedViewBeforePublication() throws {
        let rt = Runtime(state: (), viewport: Vec2(120, 80)) { _, cx in
            var root: El<Void> = col().key("win")
            if cx.a11yActive() { root = root.child(el().key("reader").role(.button).size(30, 20)) }
            return root
        }
        rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        #expect(link.service(runtime: rt, windowTitle: "Demo") == nil)
        #expect(link.publishedRevision == .none)
        rt.frame(at: 0.1)
        let tree = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        #expect(tree.updatedNodes.contains { $0.id == "reader" })
        link.deactivate()
        _ = link.receive(runtime: rt)
        rt.frame(at: 0.2)
        #expect(rt.element(byKey: "reader") == nil)
    }

    @Test func queuedClickDoesNotFollowTheSameKeyToAnotherParent() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(260, 140)) { model, _ in
            let control: El<Model> = el().key("copy").role(.button).label("Copy").size(60, 30)
                .onClick { $0.clicks += 1 }
            return col().key(model.present ? "first" : "second").child(control)
        }
        rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        link.enqueueAction(nodeID: "copy", action: .press)
        #expect(link.receive(runtime: rt))
        let old = try #require(rt.accessibilityActivity.session?.pending.first)
        rt.update(at: 0.1) { state, _ in state.present = false }
        rt.commitTree(at: 0.1, cut: true)
        let new = try #require(rt.a11yTargetIndex("copy"))
        #expect(rt.flatNodes[new].path != old.path)
        rt.drainSemanticActions(at: 0.1)
        #expect(rt.state.clicks == 0)
        _ = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        link.enqueueAction(nodeID: "copy", action: .press)
        #expect(link.receive(runtime: rt))
        rt.frame(at: 0.2)
        #expect(rt.state.clicks == 1)
    }

    @Test func queuedActionRechecksModalMembershipAtDelivery() throws {
        let rt = makeRuntime()
        rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        link.enqueueAction(nodeID: "copy", action: .press)
        #expect(link.receive(runtime: rt))
        rt.update(at: 0.1) { model, _ in model.occluded = true }
        rt.commitTree(at: 0.1, cut: true)
        rt.drainSemanticActions(at: 0.1)
        #expect(rt.state.clicks == 0)
        #expect(!rt.accessibilityActivity.hasPendingActions)
    }
}
