#if !RunePsychoScriptRuntimeOnly
import Testing
@testable import Rune
@testable import RunePsychoScript

@Suite("PsychoScript UI", .serialized)
struct RenderingTests {
    private func render(_ script: Script, _ name: String = "render", dark: Bool = false) throws -> El<Void> {
        let function = try exported(script, name)
        let element: El<Void>? = try script.tryRenderFn(dark: dark, function)
        return try #require(element)
    }

    @Test func fragmentsTemplateValuesAndLayeredProps() throws {
        let script = Script("parts", .single("""
            const ui = require("@rune/ui");
            const style = Object.freeze({ pad: 8, px: 4, w: "50%", fill: "card", radius: 7, clip: true });
            module.exports = {
                render(v) {
                    return ui.row(style, {key: "outer", pl: 2}, [
                        null, [false, ui.text("{1}: {2} / {1}", {weight: "bold"}, "Value", 3.5)],
                        ["Hi", 42, ui.spacer()], ui.col([ui.box()])]);
                },
                single() { return [null, false, ui.text(42)]; },
                empty() { return null; }
            };
            """))
        let result = try render(script)
        #expect(result.keyId == "outer")
        #expect(result.layout.padding.top == 8 && result.layout.padding.right == 4)
        #expect(result.layout.padding.left == 2 && result.layout.padding.bottom == 8)
        #expect(result.children.count == 5)
        #expect(result.children[0].plainText == "Value: 3.5 / Value")
        #expect(result.children[0].textStyle.weight == 700)
        #expect(result.children[1].plainText == "Hi" && result.children[2].plainText == "42")
        #expect(try render(script).children.count == 5)
        #expect(try render(script, "single").plainText == "42")
        let empty: El<Void>? = try script.tryRenderFn(dark: true, exported(script, "empty"))
        #expect(empty == nil)
        #expect(script.metrics.renders == 4)
        #expect(script.vm?.ctx.getUserData(UIBindings.self)?.pool != nil)
        script.collectGarbage()
        #expect(script.vm?.ctx.getUserData(UIBindings.self)?.pool == nil)
    }

    @Test func jsxHostNodeAndConsumptionOfCustomProperties() throws {
        var calls = 0
        let opts = ScriptOptions().node(HostNode("badge") { args -> El<Void> in
            calls += 1
            #expect(args.number("size") == 41)
            #expect(args.data("nested") == ["values": [1, "two"]])
            #expect(args.dark && args.reducedMotion)
            #expect(args.color("ink") == Rune.hex("#123456"))
            let node: El<Void> = col().children(args.children())
            return args.onPressWith(node, "onPress", fields: [("action", "picked")])
        }.props { _ in false })
        let source = Sources().with("init.tsx", """
            import * as ui from "@rune/ui";
            let event = null;
            export function render() {
                return <badge key="host" size={41} ink="#123456" onPress={e => {event = e}}
                        nested={{values: [1, "two"]}} pad={5}><text>nested</text></badge>
            }
            export function read() { return event; }
            """).entry("init.tsx")
        let script = Script("host-node", source, options: opts)
        script.setReducedMotion(true)
        let node = try render(script, dark: true)
        #expect(calls == 1)
        #expect(node.keyId == "host" && node.layout.padding.left == 5)
        #expect(node.children.first?.plainText == "nested")
        var state: Void = ()
        var tx = Tx()
        let press = try #require(node.handlers.onClick)
        press(&state, &tx)
        let event = try script.query("read")
        #expect(event["action"] == "picked" && event["kind"] == "press" && event["key"] == "host")
    }

    @Test func utf8LinksUnderlinesAndDefaultTextStyles() throws {
        let script = Script("rich", .single("""
            const ui = require("@rune/ui");
            module.exports = {render() {return ui.rich([
                "🚀", {text: "半", underline: true, href: "rune:half", bold: true, italic: true},
                false, null, 2, {text: "é", mono: true, strike: true, color: "#123456", underline: true}
            ], {color: "#abcdef", size: 16}); }};
            """))
        let node = try render(script)
        #expect(node.textLinks.first?.byteRange == 4..<7)
        #expect(node.textLinks.first?.href == "rune:half")
        let spans = try #require(node.richSpans)
        #expect(spans.map(\.text).joined() == "🚀半2é")
        let a = try #require(spans.first { $0.text == "半" })
        let b = try #require(spans.first { $0.text == "é" })
        #expect(a.underline && a.italic && a.weight == 700 && a.underlineColor == Rune.hex("#abcdef"))
        #expect(b.monospace && b.underlineColor == Rune.hex("#123456"))
    }

    @Test func guardedHandlesAndStrictDiagnostics() throws {
        let source = Sources.single("""
            const ui = require("@rune/ui");
            let stale;
            module.exports = {
                save() { return [stale = ui.text("text")]; },
                old() { return stale; },
                twice() { const a = ui.text("text"); return [a, a]; },
                wrong() { return 1048577; },
                strict() { return ui.box({padidng: 2}); },
                badPress() { return ui.row({onPress: 3}); },
                badText() { return ui.text("a {2}", {}, "one"); },
                nested() { let a = [false]; for (let i = 0; i < 33; i++) a = [a]; return a; }
            };
            """)
        let script = Script("guard", source, options: .init().strictProps(true))
        _ = try render(script, "save")
        for (name, expected) in [
            ("old", "earlier render"), ("twice", "only be placed once"), ("wrong", "must return a ui node"),
            ("strict", "unknown prop `padidng`"), ("badPress", "onPress must be a function"),
            ("badText", "{2} has no value"), ("nested", "nested too deeply")
        ] {
            do { _ = try render(script, name); Issue.record("Expected \(name) to fail") }
            catch let issue as ScriptError { #expect(issue.message.contains(expected), "\(issue)") }
        }
        let relaxed = Script("warn", source, options: .init().strictProps(false))
        _ = try render(relaxed, "strict")
        _ = try render(relaxed, "strict")
        #expect(relaxed.log.filter { $0.level == .warn && $0.message.contains("padidng") }.count == 1)
    }

    @Test func shrinkingAndSingleLineTextRespectExplicitMinimumWidths() throws {
        let script = Script("widths", .single("""
            const ui = require("@rune/ui");
            const base = Object.freeze({ w:300, minW:160, shrink:true });
            module.exports.render = () => ui.col([
                ui.box({ minW:160, shrink:true }),
                ui.box({ shrink:true, minW:140 }),
                ui.box({ shrink:true }),
                ui.box(base, { minW:0 }),
                ui.text("A", { minW:160, truncate:true }),
                ui.text("B", { fadeOut:true, minW:160 }),
                ui.text("C", { truncate:true })
            ]);
            """))
        let nodes = try render(script).children
        try #require(nodes.count == 7)
        for (node, width) in zip(nodes, [Float(160), 140, 0, 0, 160, 160, 0]) {
            #expect(node.layout.minWidth == .points(width))
            #expect(node.layout.flexShrink == 1)
        }
    }

    @Test func clipStylesTransitionsAndDragAxes() throws {
        let script = Script("props", .single("""
            const ui = require("@rune/ui");
            const base = Object.freeze({enter:"fade slide-up:24 spring:0.25:0.1", exit:"fade scale"});
            const box = (key, props) => ui.box(base, {key, w:40, h:40, clip:true, ...props},
                [ui.box({key:key+"-child", w:120, h:120})]);
            module.exports.render = () => ui.col({layout:true, w:200, gap:4}, [
                box("radius", {enter:"slide-left:12", exit:"none", dragAxis:"x", radius:8}),
                box("corners", {dragAxis:"y", corners:[8,4,0,0], radius:12}),
                box("negative", {dragAxis:null, radius:-4}),
                box("zero", {corners:[0,0,0,0], radius:8}),
                box("scroll", {radius:8, scrollY:true})
            ]);
            """), options: .init().strictProps(true))
        let tree = try render(script)
        let children = tree.children
        try #require(children.count == 5)
        #expect(children[0]._cold?.touchDragHorizontal == true)
        #expect(children[1]._cold?.touchDragHorizontal == false)
        #expect(children[2]._cold?.touchDragHorizontal == nil)
        let runtime = Runtime(state: (), viewport: Vec2(240, 320), reducedMotion: true) { _, _ in tree }
        _ = runtime.renderFrame(at: 0)
        let elements = runtime.elements()
        for key in ["radius", "corners", "negative", "zero", "scroll"] {
            #expect(elements.first { $0.key == key }?.clips == true)
            let child = try #require(elements.first { $0.key == key + "-child" })
            #expect(abs(child.visible[2] - 40) < 0.5 && abs(child.visible[3] - 40) < 0.5)
        }
        #expect(children[0].clipRadius == 8)
        #expect(children[1].clipCorners?.topRight == 4)
        #expect(children[2].clipRadius == nil)
        #expect(children[3].clipCorners == nil)
    }

    @Test func malformedPropsAndPlaceholderIndicesAreRejectedWithoutTruncation() throws {
        let script = Script("values", .single(#"""
            const ui = require("@rune/ui");
            module.exports = {
                render() { return ui.col([ui.text("{1} and {2}", {}, "a", 3),
                    ui.text("{-1} {} {x", {}, "a"), ui.text("{01}!", "b")]); },
                unknown() { return ui.box({["fill\0x"]: "#ff0000"}); },
                axis() { return ui.box({dragAxis:"horizontal"}); },
                number() { return ui.box({dragAxis:123}); },
                enter() { return ui.box({enter:"wobble"}); },
                exit() { return ui.box({exit:"spring:0"}); },
                layout() { return ui.box({layout:1}); },
                zero() { return ui.text("{0}", "x"); },
                absent() { return ui.text("{2147483647}", "x"); },
                tooBig() { return ui.text("{999999999999999999999}", "x"); }
            };
            """#), options: .init().strictProps(true))
        let words = try render(script).children.map(\.plainText)
        #expect(words == ["a and 3", "{-1} {} {x", "b!"])
        for (name, diagnostic) in [
            ("unknown", "unknown prop"), ("axis", "dragAxis"), ("number", "dragAxis"),
            ("enter", "enter"), ("exit", "exit"), ("layout", "layout"),
            ("zero", "{0} has no value"), ("absent", "{2147483647} has no value"),
            ("tooBig", "{999999999999999999999} has no value")
        ] {
            do {
                _ = try render(script, name)
                Issue.record("Invalid property accepted by \(name)")
            } catch let error as ScriptError {
                #expect(error.message.contains(diagnostic), "\(name) returned \(error)")
            }
        }
    }

    @Test func themesTagsAndArrayVersionsInvalidateOnlyAffectedElements() throws {
        let script = Script("cached-views", .single("""
            const ui = require("@rune/ui");
            const list = [{id: "a", v: [1]}, {id: "b", v: [1]}];
            const counts = [0, 0, 0, 0];
            module.exports = {
                render(view, label) {
                    counts[0]++;
                    return ui.col([
                        view.Memo("head", 1, () => { counts[1]++; return ui.text(label); }),
                        ui.each(list, "id", x => x.v, (x,i) => { counts[2+i]++; return ui.text(x.id); })
                    ]);
                },
                change() { list[1].v.push(2); },
                counts() { return counts; }
            };
            """))
        let f = try exported(script, "render"), read = try exported(script, "counts")
        func draw(_ version: UInt64, _ dark: Bool) throws -> El<Void>? {
            try script.renderFn("top", version: version, dark: dark, f, ["label"])
        }
        #expect(try draw(1, false)?.children.count == 3)
        _ = try draw(1, false)
        #expect(try script.evalFn(read) == [1, 1, 1, 1])
        try script.call("change")
        _ = try draw(2, false)
        #expect(try script.evalFn(read) == [2, 1, 1, 2])
        _ = try draw(2, true)
        #expect(try script.evalFn(read) == [3, 2, 2, 3])
        script.setReducedMotion(true)
        _ = try draw(2, true)
        #expect(try script.evalFn(read) == [4, 3, 3, 4])
        let tagged = try script.withEventTag(11) { try draw(2, true) }
        #expect(tagged?.keyId == script.memoPrefix + "top@11")
        #expect(try script.evalFn(read) == [5, 4, 4, 5])
    }
}
#endif
