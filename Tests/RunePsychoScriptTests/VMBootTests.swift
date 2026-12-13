#if !RunePsychoScriptRuntimeOnly
import Testing
@testable import Rune
@testable import RunePsychoScript

// crates/rune-psychoscript/src/vm_boot_tests.rs
@Suite("PsychoScript boot image and lazy host nodes", .serialized)
struct VMBootTests {
    @Test func globalsTimersLogsAndDisposalAreLocalToEachSession() throws {
        let sources = Sources.single("""
            let fired = 0;
            task.signal.addEventListener("abort", onDisposed);
            module.exports = {
              dirty() {
                AbortController.prototype.a = AbortSignal.prototype.b = task.c = console.d = 1;
                const controller = new AbortController();
                controller.abort("done");
                console.log("first");
                return { id: setTimeout(() => ++fired, 50), aborted: controller.signal.aborted };
              },
              fresh(id) {
                clearTimeout(id);
                console.log("second");
                return { id: setTimeout(() => fired += 10, 50),
                         clean: [AbortController.prototype.a, AbortSignal.prototype.b,
                                 task.c, console.d, console.assert, console.trace]
                                .every(x => x === undefined) &&
                                typeof __rune_prelude_init === "undefined" &&
                                !new AbortController().signal.aborted };
              },
              state() { return [fired, task.signal.aborted]; }
            };
            """)
        var disposed = [Int]()
        func make(_ n: Int) -> Script {
            let opts = ScriptOptions().memoryLimit(n * 16 << 20).setup { host in
                host.global("onDisposed", host.ctx.newLocalFn("onDisposed") { _, _ in
                    disposed.append(n)
                    return .undefined
                })
            }
            return Script("vm\(n)", sources, options: opts)
        }
        let a = make(1), b = make(2)
        let first = try a.query("dirty")
        let second = try b.query("fresh", [first["id"]])
        #expect(first["aborted"] == true && second["clean"] == true)
        #expect(first["id"].asI64 != nil && first["id"] == second["id"])
        #expect(a.log.map(\.message) == ["first"])
        #expect(b.log.map(\.message) == ["second"])
        a.poll(0.1)
        #expect(try a.query("state") == [1, false])
        #expect(disposed.isEmpty)
        try a.reload(.single("module.exports = {};"))
        #expect(disposed == [1])
        #expect(try b.query("state") == [0, false])
        b.poll(0.1)
        #expect(try b.query("state") == [10, false])
    }

    @Test func onlyLiveUnborrowedSessionsChargeTheSharedImage() throws {
        var seen = Set<ObjectIdentifier>()
        let broken = Script("failed", .single("throw Error('failed')"))
        #expect(broken.allocatedBytesDedup(&seen) == AllocatedBytes())
        #expect(broken.memory == 0 && seen.isEmpty)
        let src = Sources.single("""
            module.exports = {
              attach() {
                const a = [], b = [];
                for (let i = 0; i < 2000; ++i) {
                  a.push({i, value: "proto-" + i + "x".repeat(48)});
                  b.push({i, value: "task-" + i + "y".repeat(48)});
                }
                AbortController.prototype.stash = a; task.stash = b;
                return a.length + b.length;
              },
              detach() { delete AbortController.prototype.stash; delete task.stash; }
            };
            """)
        let first = Script("first", src), second = Script("second", src)
        first.withCtx { _ in
            #expect(first.memory == 0)
            #expect(first.allocatedBytes == AllocatedBytes())
            #expect(first.allocatedBytesDedup(&seen) == AllocatedBytes())
            #expect(seen.isEmpty)
        }
        let base = first.allocatedBytesDedup(&seen)
        #expect(base.heap == first.memory && base.heap > 0)
        #expect(base.shared == bootImageRetainedBytes() && base.shared > 0)
        #expect(base.host > 0)
        #expect(first.allocatedBytesDedup(&seen).total == 0)
        #expect(second.allocatedBytes.shared == base.shared)
        let other = second.allocatedBytesDedup(&seen)
        #expect(other.shared == 0 && other.heap > 0)
        #expect(try first.query("attach") == 4000)
        let peak = first.allocatedBytes
        #expect(peak.heap > base.heap + 100_000)
        try first.call("detach")
        first.collectGarbage()
        #expect(first.memory < peak.heap / 2)
        #expect(first.allocatedBytes.total < peak.total)
        let live = first.allocatedBytes
        let before = first.hostRetainedBytes
        first.prewarm()
        let spare = try #require(first.spare)
        #expect(first.allocatedBytes.heap == live.heap)
        #expect(first.hostRetainedBytesDedup(&seen) >= before + spare.session.memoryBytes)
        #expect(first.hostRetainedBytesDedup(&seen) == 0)
        #expect(spare.session.allocatedBytesDedup(&seen).total == 0)
    }

    private func render(_ script: Script) throws -> El<Void> {
        let result: El<Void>? = try script.tryRenderFn(dark: false, exported(script, "render"))
        return try #require(result)
    }

    @Test func enumeratingDescriptorsIsLazyAndRepeatedLookupCachesOnlyUsedNodes() throws {
        var options = ScriptOptions()
        for index in 0..<47 {
            options = options.node(HostNode("customNode\(index)") { args -> El<Void> in
                text("node-\(index):\(args.content ?? "")")
            })
        }
        let script = Script("lazy", .single("""
            const ui = require("@rune/ui");
            const desc = k => Object.getOwnPropertyDescriptor(ui, k);
            module.exports = {
              inspect() {
                const keys = Object.keys(ui);
                return keys.includes("box") && keys.includes("customNode0") &&
                       keys.includes("customNode46") && "customNode0" in ui &&
                       !("missing" in ui) && ui.missing === undefined &&
                       keys.filter(k => k.startsWith("customNode")).every(k => {
                         const d = desc(k);
                         return d.enumerable && d.configurable && typeof d.get === "function" && !("value" in d);
                       });
              },
              access() {
                const { customNode0, customNode5 } = require("@rune/ui");
                const d = desc("customNode0");
                return [customNode0.name, customNode5.name, customNode0 === ui.customNode0,
                        customNode5 === ui.customNode5, d.value === customNode0,
                        d.writable && d.enumerable && d.configurable && !("get" in d),
                        typeof desc("customNode46").get === "function"];
              },
              render() {
                return ui.col([ui.customNode0("first"), ui.customNode5("fifth"), ui.customNode0("again")]);
              }
            };
            """), options: options)
        let ctx = try #require(script.vm?.ctx)
        let next = ctx.nextFunction
        #expect(try script.query("inspect") == true)
        #expect(ctx.nextFunction == next)
        #expect(try script.query("access") == ["customNode0", "customNode5", true, true, true, true, true])
        #expect(ctx.nextFunction == next + 2)
        for _ in 0..<2 {
            let children = try render(script).children
            #expect(children.map(\.plainText) == ["node-0:first", "node-5:fifth", "node-0:again"])
        }
        #expect(ctx.nextFunction == next + 2)
    }

    private func node(_ name: String, _ label: String) -> HostNode {
        HostNode(name) { _ -> El<Void> in text(label) }
    }

    @Test func duplicateNamesBuiltinShadowingAndTamperResistantJSX() throws {
        let options = ScriptOptions().node(node("dup", "first"))
            .node(node("dup", "second")).node(node("box", "custom-box"))
        let script = Script("shadow", Sources().with("init.tsx", """
            const ui = require("@rune/ui");
            delete ui.dup;
            Object.defineProperty(ui, "box", {value: () => ui.text("hijacked")});
            export function render() { return <col><dup/><box/></col>; }
            """), options: options)
        #expect(try render(script).children.map(\.plainText) == ["second", "custom-box"])
    }

    @Test func gettersAssignmentInheritanceAndJSXShareAStableCacheEvenWhenFrozen() throws {
        let keys = ["assigned", "inherited", "extracted", "frozenNode", "sharedNode", "hex", "each", "h"]
        let opts = keys.reduce(ScriptOptions()) { $0.node(node($1, $1)) }
        let script = Script("frozen", Sources().with("init.tsx", """
            const ui = require("@rune/ui");
            export function mutate() {
              const desc = k => Object.getOwnPropertyDescriptor(ui, k);
              const custom = () => ui.text("replaced");
              ui.assigned = custom;
              const a = desc("assigned");
              const child = Object.create(ui);
              child.inherited = 42;
              const getter = desc("extracted").get;
              ui.extracted = custom;
              const saved = getter();
              Object.freeze(ui);
              return ui.assigned === custom && a.writable && !("get" in a) &&
                child.inherited === 42 && Object.hasOwn(child, "inherited") &&
                typeof desc("inherited").get === "function" && typeof saved === "function" &&
                ui.extracted === custom && typeof ui.frozenNode === "function" &&
                ui.frozenNode === ui.frozenNode && typeof ui.h === "function";
            }
            export function reserved() {
              return ["h", "Fragment", "each", "hex"].every(tag => {
                try { ui.h(tag, null); return false; }
                catch (e) { return String(e).includes("unknown JSX element <" + tag + ">"); }
              });
            }
            export function render() {
              return <col><sharedNode/>{ui.sharedNode()}{ui.frozenNode()}</col>;
            }
            """), options: opts)
        let ctx = try #require(script.vm?.ctx)
        let next = ctx.nextFunction
        #expect(try script.query("mutate") == true)
        #expect(try script.query("reserved") == true)
        #expect(ctx.nextFunction == next + 2)
        #expect(try render(script).children.map(\.plainText) == ["sharedNode", "sharedNode", "frozenNode"])
        #expect(ctx.nextFunction == next + 3)
    }

    @Test func jsxReflectsSetupRemovalOverridesAndCustomGetters() throws {
        let opts = ScriptOptions().node(node("removed", "bad")).node(node("bySet", "bad"))
            .node(node("byGetter", "bad")).node(node("kept", "lazy")).setup { host in
                let ui = try #require(host.getModule("@rune/ui"))
                let ctx = host.ctx
                let makeText = try ctx.required(ui, "text")
                ctx.objSetStr(ui, "bySet", ctx.newLocalFn("override") { cx, args in
                    try cx.callFnVal(makeText, args: [cx.newStr("set"), args[0]])
                })
                let install = try ctx.evalModule("""
                    return u => {
                      delete u.removed;
                      for (const name of ["byGetter", "newGetter"]) {
                        Object.defineProperty(u, name, {
                          enumerable: true, configurable: true,
                          get() { return props => u.text(name, props); }
                        });
                      }
                    };
                    """)
                _ = try ctx.callFnVal(install, args: [ui])
            }
        let script = Script("setup", Sources().with("init.tsx", """
            export function removedTag() {
              try { return <removed/>; } catch (e) { return String(e); }
            }
            export function render() {
              return <col><bySet key="a"/><byGetter/><newGetter/><kept/></col>;
            }
            """), options: opts)
        let issue = try script.query("removedTag").asStr
        #expect(issue?.contains("unknown JSX element <removed>") == true)
        let children = try render(script).children
        #expect(children.map(\.plainText) == ["set", "byGetter", "newGetter", "lazy"])
        #expect(children.first?.keyId == "a")
    }
}
#endif
