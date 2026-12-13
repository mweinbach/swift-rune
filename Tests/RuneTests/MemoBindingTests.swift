import Testing
@testable import Rune

@Suite("Memo and portal bindings see mounted paths")
struct MemoBindingTests {
    private final class Calls {
        var bindings: Set<String> = []
        var builds = 0
    }

    @Test func movingAMemoBindsTheNewPathWithoutPatchingItsTemplate() throws {
        let calls = Calls()
        let runtime = Runtime(state: false, viewport: Vec2(200, 160), pixelScale: 1) { shifted, _ in
            let group: El<Bool> = memo("group", 1) {
                calls.builds += 1
                return col().child(el().bindPath { path, patch in
                    calls.bindings.insert(path)
                    patch.child(el().key("attached").size(10, 10))
                })
            }
            return col().key(shifted ? "later" : "first").sizeFull().child(group)
        }
        _ = runtime.frame(at: 0)
        let original = try #require(runtime.flatNodes.first { $0.key == "attached" })
        #expect(calls.bindings == ["/@first/@group/0"])
        #expect(original.path == "/@first/@group/0/@attached")
        runtime.update { moved, _ in moved = true }
        _ = runtime.frame(at: 0.1)
        #expect(calls.bindings == ["/@first/@group/0", "/@later/@group/0"])
        #expect(calls.builds == 1)
        #expect(runtime.flatNodes.filter { $0.key == "attached" }.map(\.path) == ["/@later/@group/0/@attached"])
    }

    @Test func nestedPortalsBindAfterRelocationEvenWithoutATarget() throws {
        let calls = Calls()
        let runtime = Runtime(state: false, viewport: Vec2(400, 200), pixelScale: 1) { hasTarget, _ in
            let inner: El<Bool> = el().key("inside").size(20, 20).bindPath { path, _ in
                calls.bindings.insert(path)
            }
            let outer: El<Bool> = col().key("popup").portal("inner", inner)
                .child(el().overlayTarget("inner")).bindPath { path, patch in
                    calls.bindings.insert(path)
                    patch.child(el().key("binding-child").bindPath { path, _ in calls.bindings.insert(path) })
                }
            var root: El<Bool> = col().key("root").sizeFull().child(
                memo("origin", 1) { col().child(el().key("owner").portal("pane", outer)) }
            )
            if hasTarget { root = root.child(el().overlayTarget("pane")) }
            return root
        }
        for time in [0.0, 0.1] {
            if time > 0 { runtime.update { state, _ in state = true } }
            calls.bindings.removeAll()
            _ = runtime.frame(at: time)
            let names: Set<String> = ["popup", "inside", "binding-child"]
            let expected = Set(runtime.flatNodes.filter { names.contains($0.key ?? "") }.map(\.path))
            #expect(expected.count == 3)
            #expect(calls.bindings == expected)
        }
    }

    @Test func virtualRowsBindToOpaqueStorageKeys() throws {
        let calls = Calls()
        let runtime = Runtime(state: (), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            col().key("viewport").size(200, 120).scroll().child(
                col().key("rows").wFull().virtualOverscan(0, 0)
                    .virtualRows(10, 24, key: { _, i in "ä\(i)" }) { _, index in
                        col().h(24).child(el().key("leaf-\(index)").bindPath { path, _ in
                            calls.bindings.insert(path)
                        })
                    }
            )
        }
        _ = runtime.frame(at: 0)
        let mounted = runtime.flatNodes.filter { $0.key?.hasPrefix("leaf-") == true }
        #expect(mounted.count >= 5)
        for node in mounted {
            #expect(calls.bindings.contains(node.path))
        }
    }

    @Test func onlyMatchingSealedChildrenCanSupplyTheTraits() {
        var root: El<Void> = col().child(text("unchanged"))
        root.sealMemo()
        #expect(!Runtime<Void>.authoredTraits(root).bindings)
        root.children[0] = col().child(el().bindPath { _, _ in })
        #expect(Runtime<Void>.authoredTraits(root).bindings)
        let updated = root.portal("host", el())
        #expect(Runtime<Void>.authoredTraits(updated).portals)
    }
}
