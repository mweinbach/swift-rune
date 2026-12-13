// crates/rune/src/tooling/trace/tree.rs, runtime/commit/path.rs and a11y/dump.rs
import Foundation
import Testing
@testable import Rune

@Suite("Headless tree paths and semantic projection")
struct HeadlessDumpParityTests {
    private typealias Object = [String: Any]

    @Test func traceCaretUsesTheInsertionLineAndKeepsPaintedBarInsetsNative() throws {
        for scale: Float in [1, 2] {
            let rt = Runtime(state: TextEdit("abc"), viewport: Vec2(180, 60), pixelScale: scale) { _, _ in
                textInput(key: "i", \TextEdit.self).size(180, 60).font(TextStyle(size: 16).lh(30))
                    .autofocus().caretStyle(CaretStyle(width: 4, inset: 2, radius: 3))
            }
            _ = rt.frame(at: 0)
            let native = try #require(rt.element(byKey: "i")?.caret)
            let tree = try #require(JSONSerialization.jsonObject(with: rt.headlessTreeJSONData()) as? Object)
            let elements = try #require(tree["elements"] as? [Object])
            let caret = try #require(elements.first?["caret"] as? [Double])
            try #require(caret.count == 4)
            #expect(caret[2] == 4 && caret[3] == 30)
            #expect(abs(native[3] - 20) < 0.01)
            #expect(abs(caret[1] + 5 - Double(native[1])) < 0.01)
        }
    }

    @Test func traceSelectionIsCopiedTextAndSecureFieldsStayRedacted() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(320, 160), pixelScale: 1) { _, _ in
            col().key("root").wFull()
                .child(text("abc xyz").key("copy").selectable().uncopied(3..<4))
                .child(el().key("flag").size(24, 24).selected("true").a11yValue("on").description("").a11yHidden())
                .child(text("private").key("pin").selectable().selected("private").secure())
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.selectText("copy", range: 1..<6) }
        _ = rt.frame(at: 1.0 / 60)
        let dump = try rt.headlessTreeJSONData()
        let tree = try #require(JSONSerialization.jsonObject(with: dump) as? Object)
        let elements = try #require(tree["elements"] as? [Object])
        let copy = try #require(elements.first { $0["key"] as? String == "copy" })
        #expect(copy["selected"] as? String == "bcxy")
        let flag = try #require(elements.first { $0["key"] as? String == "flag" })
        #expect(flag["selected"] == nil && flag["description"] == nil)
        #expect(flag["a11yValue"] == nil && flag["a11yHidden"] == nil)
        let live = try #require(rt.element(byKey: "flag"))
        #expect(live.selected == "true" && live.a11yHidden && live.a11yValue == "on")
        let pin = try #require(elements.first { $0["key"] as? String == "pin" })
        #expect(pin["text"] == nil && pin["selected"] == nil)
    }

    @Test func fieldPaintClipAndAuthoredClipsAreIndependent() throws {
        struct State { var content = TextEdit("sample") }
        let rt = Runtime(state: State(), viewport: Vec2(320, 160), pixelScale: 1) { _, _ in
            let template = textInput(key: "auto", \State.content).label("Sample").size(120, 28)
            return col().key("root").wFull()
                .child(template)
                .child(template.key("explicit").clip())
                .child(template.key("rounded").clipRounded(4))
        }
        _ = rt.frame(at: 0)
        let tree = try #require(JSONSerialization.jsonObject(with: rt.headlessTreeJSONData()) as? Object)
        let elements = try #require(tree["elements"] as? [Object])
        let clipped = elements.filter { $0["clips"] as? Bool == true }
        #expect(clipped.compactMap { $0["key"] as? String } == ["explicit", "rounded"])
        #expect(rt.element(byKey: "auto")?.clips == true)
    }

    @Test func pressFocusUsesThePortableWebFocusPolicy() throws {
        for web in [false, true] {
            let rt = Runtime<Void>(state: (), viewport: Vec2(320, 160), pixelScale: 1) { _, cx in
                if web { cx.webFocus() }
                return col().key("root").wFull()
                    .child(el().key("press").label("Press").size(24, 24).onPress { _ in })
                    .child(el().key("opt-out").label("Opt out").size(24, 24).onPress { _ in }.focusable(false))
                    .child(el().key("manual").size(24, 24).focusable())
                    .child(el().key("faint").size(24, 24).opacity(0.0005).focusable())
                    .child(el().key("hidden").size(24, 24).opacity(0).focusable())
            }
            _ = rt.frame(at: 0)
            let tree = try #require(JSONSerialization.jsonObject(with: rt.headlessTreeJSONData()) as? Object)
            let elements = try #require(tree["elements"] as? [Object])
            let stops = elements.filter { $0["focusable"] as? Bool == true }
            #expect(stops.compactMap { $0["key"] as? String } == (web ? ["press", "manual", "faint"] : ["manual", "faint"]))
            #expect(rt.element(byKey: "press")?.focusable == true)
        }
    }

    @Test func initialFocusMountsTheCurrentWindowBeforeItsVirtualFill() throws {
        final class Events {
            var views = 0
            var focus: [Bool] = []
        }
        func makeList() -> Runtime<Events> {
            Runtime(state: Events(), viewport: Vec2(720, 640), pixelScale: 1) { state, _ in
                state.views += 1
                let rows: El<Events> = col().wFull().key("rows").growth()
                    .virtualRows(1000, 28, key: { _, i in "row-\(i)" }) { _, _ in
                        el().wFull().h(28)
                    }
                return col().key("surface").sizeFull()
                    .onWindowFocus { s, focused, tx in s.focus.append(focused); tx.liveOnly() }
                    .child(el().key("__v_top_spacer").h(74.75))
                    .child(col().key("viewport").grow(1).minH(0).wFull().scrollY(stickBottom: false).child(rows))
            }
        }
        let plain = makeList()
        plain.frame(at: 0)
        let first = try #require(plain.virtualLists.values.first?.lastMountedRange)
        plain.frame(at: 0)
        let second = try #require(plain.virtualLists.values.first?.lastMountedRange)
        #expect(second.count > first.count)

        let active = makeList()
        active.windowFocus(true, at: 0)
        active.frame(at: 0)
        #expect(active.state.focus == [true])
        #expect(active.state.views == 1)
        #expect(active.virtualLists.values.first?.lastMountedRange == second)
        #expect(active.elements().contains { $0.key == "__v_bot_spacer" })
        let data = try active.headlessTreeJSONData()
        let tree = try #require(JSONSerialization.jsonObject(with: data) as? Object)
        let nodes = try #require(tree["elements"] as? [Object])
        let keys = nodes.compactMap { $0["key"] as? String }
        #expect(keys.contains("__v_top_spacer"))
        #expect(!keys.contains("__v_bot_spacer"))
        #expect(keys.filter { $0.hasPrefix("row-") }.count == second.count)
    }

    @Test func traceKeysKeepNativeNamesAndTreeOrderIndependentOfStickyPaint() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 160), pixelScale: 1) { _, _ in
            col().sizeFull().key("panel").traceKey("host")
                .child(el().key("section-title").traceKey("head").size(250, 28).stickyTop())
                .child(col().key("first").child(el().key("Left").traceKey("row-0").size(120, 24)))
                .child(col().key("second").child(el().key("Right").traceKey("row-0").size(120, 24)
                    .child(el().key("fill").size(40, 20))))
        }
        _ = rt.frame(at: 0)
        let named = try #require(rt.element(byKey: "Right"))
        #expect(rt.element(byKey: "second/row-0")?.path == named.path)
        #expect(rt.element(byKey: "first/row-0")?.key == "Left")
        #expect(rt.find("row-0") == rt.find("Left"))
        let point = try rt.findShown("Right")
        #expect(rt.find("host/second/row-0") == point)
        #expect(try rt.findShown("second/row-0") == point)
        #expect(rt.find("second/row-0/fill") == rt.find("fill"))
        #expect(rt.contains("second/row-0", x: point.x, y: point.y))

        let dump = try rt.headlessTreeJSONData()
        let tree = try #require(JSONSerialization.jsonObject(with: dump) as? Object)
        let elements = try #require(tree["elements"] as? [Object])
        #expect(elements.compactMap { $0["key"] as? String } == ["host", "head", "first", "row-0", "second", "row-0", "fill"])
        #expect(elements.last?["path"] as? String == "host/second/row-0/fill")
        #expect(rt.elements().compactMap(\.key).contains("section-title"))
        #expect(rt.elements().compactMap(\.key).contains("Right"))
        #expect(!rt.elements().contains { $0.key == "row-0" })
    }

    @Test func paintedReportsKeepModalIsolationLocalToTheHost() throws {
        for scoped in [true, false] {
            let rt = Runtime(state: true, viewport: Vec2(300, 240), pixelScale: 1) { open, _ in
                var host: El<Bool> = col().key("host").size(280, 160)
                    .child(el().size(100, 24).key("behind").focusable(true))
                if open {
                    let dialog: El<Bool> = col().key("dialog").size(180, 80)
                        .modal(true).role(.dialog).label("Info")
                        .child(el().key("inside").size(100, 24).focusable(true))
                    host = host.child(scoped ? dialog.modalScope("host") : dialog)
                }
                return col().sizeFull()
                    .child(el().key("outside").size(100, 24).focusable(true))
                    .child(host)
            }
            _ = rt.renderFrame(at: 0)
            let behind = try #require(rt.element(byKey: "behind"))
            #expect(behind.inert && !behind.focusable)
            #expect(rt.element(byKey: "host")?.inert == true)
            #expect(rt.element(byKey: "outside")?.inert == !scoped)
            #expect(rt.element(byKey: "dialog")?.inert == false)
            let inside = try #require(rt.element(byKey: "inside"))
            #expect(!inside.inert && inside.focusable)
            rt.update { open, tx in
                open = false
                tx.instant()
            }
            _ = rt.renderFrame(at: 0.1)
            #expect(rt.element(byKey: "behind")?.inert == false)
            #expect(rt.element(byKey: "outside")?.inert == false)
        }
    }

    @Test func paintedTreeUsesTheLogicalRadiusBeforeScale() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 160), pixelScale: 2) { _, _ in
            col().sizeFull()
                .child(el().key("box").size(140, 72).bg(.black).rounded(12).scale(0.75))
        }
        _ = rt.renderFrame(at: 0)
        let box = try #require(rt.element(byKey: "box"))
        #expect(box.scale == 0.75)
        #expect(box.radius == 12)
        let data = try rt.headlessTreeJSONData()
        let tree = try #require(JSONSerialization.jsonObject(with: data) as? Object)
        let rows = try #require(tree["elements"] as? [Object])
        let entry = try #require(rows.first { $0["key"] as? String == "box" })
        #expect(entry["radius"] as? Int == 12)
    }

    @Test func headlessTextUsesResolvedFamiliesAndLeavesNativeStylesIntact() throws {
        let stack = "Missing Example Face, Inter, sans-serif"
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 160), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(text("AV").key("label").font(TextStyle(size: 16, family: .custom(stack))))
                .child(text("012").key("digits").font(TextStyle(size: 16, family: .monospace)))
        }
        _ = rt.renderFrame(at: 0)
        let data = try rt.headlessTreeJSONData()
        let tree = try #require(JSONSerialization.jsonObject(with: data) as? Object)
        let rows = try #require(tree["elements"] as? [Object])
        for (key, family) in [("label", FontFamily.custom(stack)), ("digits", .monospace)] {
            let info = try #require(rows.first { $0["key"] as? String == key })
            let style = try #require(info["textStyle"] as? Object)
            #expect(style["family"] as? String == rt.textSystem.resolvedFamily(for: family))
        }
        #expect(rt.element(byKey: "label")?.textStyle?.family == stack)
    }

    #if os(Linux)
    @Test func symbolAndTextWithOneStackReportTheirOwnShapedFaces() throws {
        guard systemFontsEnabled(),
              let reference = DefaultFontFaceCache.shared.resolve("Noto Sans Symbols"),
              let data = SystemFontFiles.shared.load(reference.path),
              let face = InstalledFontFace(data, index: reference.face),
              face.countMapped(["⌕"]) == 1 else { return }
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 160), pixelScale: 2) { _, _ in
            col().sizeFull()
                .child(text("Search").key("label"))
                .child(text("⌕").key("symbol"))
                .child(text("Search ⌕").key("mixed"))
        }
        _ = rt.renderFrame(at: 0)
        let dataJSON = try rt.headlessTreeJSONData()
        let tree = try #require(JSONSerialization.jsonObject(with: dataJSON) as? Object)
        let rows = try #require(tree["elements"] as? [Object])
        func family(_ key: String) throws -> String {
            let row = try #require(rows.first { $0["key"] as? String == key })
            let style = try #require(row["textStyle"] as? Object)
            return try #require(style["family"] as? String)
        }
        let main = try family("label")
        #expect(try family("mixed") == main)
        // A newer distribution may move this symbol to an earlier family.
        let stack = SystemFontFallbackRules.linuxSymbolFallbacks
        let expected = stack.lazy.compactMap { name -> String? in
            guard let file = DefaultFontFaceCache.shared.resolve(name),
                  let bytes = SystemFontFiles.shared.load(file.path),
                  let font = InstalledFontFace(bytes, index: file.face),
                  font.countMapped(["⌕"]) == 1 else { return nil }
            return font.family
        }.first
        #expect(try family("symbol") == expected)
    }
    #endif

    @Test func traceClicksMatchWholeAuthoredAncestors() throws {
        let rt = Runtime<Int>(state: -1, viewport: Vec2(300, 220), pixelScale: 1) { _, _ in
            let rows = ["row/0", "0", "#group", "é", "e\u{301}"]
            return col().key("form").children(rows.enumerated().map { i, title in
                col().key(title).child(row().child(
                    el().key("native-\(i)").traceKey("control").size(110, 28)
                        .label(title).onPress { $0 = i }
                ))
            })
        }
        _ = rt.frame(at: 0)
        for (index, selector) in ["row/0", "0", "#group", "é", "e\u{301}"].enumerated() {
            let scoped = selector + "/control"
            let native = "native-\(index)"
            #expect(rt.find(scoped) == rt.find(native))
            #expect(try rt.findShown(scoped) == rt.findShown(native))
            #expect(rt.element(byKey: scoped)?.key == native)
            try rt.tryClick(scoped)
            #expect(rt.state == index)
        }
        #expect(rt.find("form/group/control") == nil)
        #expect(rt.find("form/#group/control") == rt.find("native-2"))
        #expect(rt.find("form/0/control") == rt.find("native-1"))
    }

    @Test func implementationKeysKeepNativeIdentityAndPortableSiblingPositions() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(180, 120), pixelScale: 1) { _, _ in
            col().key("root").sizeFull()
                .child(el().key("first").size(120, 20))
                .child(row().key("swift-only").traceByPosition().size(120, 20)
                    .child(el().key("swift-label").traceKey("label").role(.text).label("9s").size(40, 20)))
                .child(el().key("next").traceByPosition().size(100, 20))
        }
        _ = rt.renderFrame(at: 0)
        let tree = try #require(JSONSerialization.jsonObject(with: rt.headlessTreeJSONData()) as? Object)
        let rows = try #require(tree["elements"] as? [Object])
        #expect(rows.compactMap { $0["path"] as? String } == ["root", "root/first", "root/#1", "root/#1/label", "root/#2"])
        #expect(rows.compactMap { $0["key"] as? String } == ["root", "first", "label"])
        let label = try #require(rows.first { $0["key"] as? String == "label" })
        #expect(label["text"] as? String == "9s")
        #expect(rt.element(byKey: "swift-only")?.key == "swift-only")
        #expect(rt.find("root/#1") == rt.find("swift-only"))
        #expect(rt.find("root/#1/label") == rt.find("swift-label"))
        #expect(try rt.findClickPoint("root/#1/label") == rt.findClickPoint("swift-label"))
        #expect(rt.element(byKey: "root/#2")?.key == "next")
    }

    @Test func nativeKeysWinBeforeTraceAliases() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(el().key("named").traceKey("indexed").size(100, 20))
                .child(el().key("indexed").size(125, 35))
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "indexed")?.rect[2] == 125)
        #expect(rt.find("indexed") == Vec2(62.5, 37.5))
    }

    @Test func reservedCharactersRemainOneAddressableSegment() throws {
        let keys = ["", "#", "#0", "#04", "#p", "#p94", "#!", "#!a%2F", "%", "a/b%2F", "a/\u{301}b", "#!\u{301}x", "/\u{301}x", "\u{301}/b", "é"]
        let outputs = ["#!", "#", "#!#0", "#!#04", "#!#p", "#!#p94", "#!#!", "#!#!a%252F", "%",
                       "#!a%2Fb%252F", "#!a%2F\u{301}b", "#!#!\u{301}x", "#!%2F\u{301}x", "#!\u{301}%2Fb", "é"]
        for (key, expected) in zip(keys, outputs) {
            let path = pathSegment(key)
            #expect(path.utf8.elementsEqual(expected.utf8))
            #expect(childPath("", key).utf8.elementsEqual(expected.utf8))
            #expect(childPath("#0", key).utf8.elementsEqual(("#0/" + expected).utf8))
            let decoded = try #require(InteractionNames.decodeKeySegment(path[...]))
            #expect(decoded.utf8.elementsEqual(key.utf8))
        }
    }

    @Test func scriptCanReuseReportedPathsWithoutChangingSwiftIdentity() throws {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(320, 200), pixelScale: 1) { _, _ in
            col().size(320, 200).bg(.white)
                .child(el().size(20, 20))
                .child(row().key("controls/x").size(100, 40)
                    .child(el().key("#1").size(16, 12).role(.checkbox).label("Bold").checked(true)))
                .child(el().key("#p").size(40, 10))
        }
        _ = runtime.frame(at: 0)
        let trace = try runtime.headlessTreeJSONData()
        let tree = try #require(JSONSerialization.jsonObject(with: trace) as? Object)
        let elements = try #require(tree["elements"] as? [Object])
        let paths = elements.compactMap { $0["path"] as? String }
        #expect(paths == ["#0", "#0/#0", "#0/#!controls%2Fx", "#0/#!controls%2Fx/#!#1", "#0/#!#p"])
        #expect(elements.first?["fill"] as? String == "#ffffffff")
        let native = try #require(runtime.enrichedTreeJSON()["elements"] as? [Object])
        #expect(native.first?["path"] as? String == "/0")
        #expect(native.first?["fill"] as? String == "#ffffff")
        let control = try #require(native.first { $0["key"] as? String == "#1" })
        #expect(control["checked"] != nil)
        let original = try #require(control["path"] as? String)
        let point = try runtime.findShown("#1")
        #expect(try runtime.findShown("#0/#!controls%2Fx/#!#1") == point)
        #expect(try runtime.findShown(original) == point)
        #expect(try runtime.findShown("#0/#0") == runtime.findShown("/0/0"))
    }

    @Test func windowContainsTheKeyedRootEvenWhenItsKeyIsRoot() throws {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(180, 120), pixelScale: 1) { _, _ in
            col().key("root").size(180, 120)
                .child(text("First"))
                .child(el().key("opt-in").role(.checkbox).checked(false).label("Email").size(20, 20))
        }
        runtime.windowTitle = "Options"
        _ = runtime.frame(at: 0)
        let window = try #require(runtime.treeJSON()["accessibility"] as? Object)
        #expect(window["role"] as? String == "window")
        #expect(window["key"] == nil)
        #expect(window["name"] as? String == "Options")
        let children = try #require(window["children"] as? [Object])
        let group = try #require(children.first)
        #expect(group["key"] as? String == "root")
        let items = try #require(group["children"] as? [Object])
        #expect(items.first?["role"] as? String == "label")
        #expect(items.first?["key"] == nil)
        #expect(items.last?["role"] as? String == "check-box")
        #expect(items.last?["states"] as? [String] == ["unchecked"])
        #expect(children.last?["role"] as? String == "status")
        #expect(children.last?["states"] as? [String] == ["live-polite"])
        #expect(children.last?["key"] == nil)
        let swift = AccessibilityDump.dictionary(from: runtime.accessibilitySnapshot())
        #expect(swift["key"] as? String == "root")
        let direct = try #require(swift["children"] as? [Object])
        #expect(direct.first?["role"] as? String == "text")
        #expect(direct.last?["role"] as? String == "checkbox")
    }
}
