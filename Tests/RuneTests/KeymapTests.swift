// crates/rune/src/input/{keymap_tests,keymap/parity_tests,keymap/machine_tests,chord_tests}.rs
import Testing
@testable import Rune

@Suite("Declarative key sequences and contextual binding resolution")
struct KeymapTests {
    private enum Save: Action { static let id = "file.save" }
    private let root = KeyContext().withTag("Workspace")
    private let editor = KeyContext().withTag("Editor").withKV("mode", "normal")

    private func ctrl(_ c: Character) -> StrokeRef {
        StrokeRef(KeyEvent(key: .command(c), mods: Mods(ctrl: true)), keyPlatform: .linux)
    }

    @Test func heldModifierKeycapsFoldCommandAndLocalizeOnlyWords() {
        let all = Mods(shift: true, ctrl: true, alt: true, cmd: true, logo: true)
        #expect(modifierKeycaps(.none).isEmpty)
        #expect(modifierKeycaps(all, on: .mac) == ["⌃", "⌥", "⇧", "⌘"])
        #expect(modifierKeycaps(all, on: .windows) == ["Ctrl", "Alt", "Shift", "Super"])
        #expect(modifierKeycaps(Mods(cmd: true), on: .linux) == ["Ctrl"])
        #expect(modifierKeycaps(Mods(ctrl: true, cmd: true), on: .mac) == ["⌃", "⌘"])
        #expect(modifierKeycaps(Mods(ctrl: true, cmd: true), on: .linux) == ["Ctrl"])
        #expect(modifierKeycaps(Mods(cmd: true, logo: true), on: .mac) == ["⌘"])
        #expect(Keycaps.modGlyphs(all) == "⌃⌥⇧⌘")
    }

    @Test func sequenceGrammarAndPlatformLabels() throws {
        let pair = try KeySequence.parse("Ctrl+K Ctrl+S")
        #expect(pair == KeySequence("ctrl + k ctrl + s"))
        #expect(pair.description == "ctrl+k ctrl+s")
        #expect(pair.label(on: .windows) == "Ctrl+K Ctrl+S")
        #expect(pair.keycaps(on: .mac) == ["⌃K", "⌃S"])
        #expect(KeySequence("g c c").count == 3)
        #expect(KeySequence("mod + + s") == KeySequence("mod++ s"))
        #expect(KeySequence("ctrl+k + s").description == "ctrl+k plus s")
        #expect(KeySequence("+ +").count == 2)
        #expect(KeySequence("ctrl + , ctrl + s").description == "ctrl+comma ctrl+s")
        #expect(KeySequence("mod+, mod+s").description == "mod+comma mod+s")
        #expect(KeySequence("ctrl+k ctrl+,").description == "ctrl+k ctrl+comma")
        #expect(KeySequence("mod+k").keycaps(on: .windows) == ["Ctrl", "K"])
        #expect(pair.starts(with: KeySequence("mod+k").chords, on: .linux))
        #expect(!pair.starts(with: KeySequence("mod+k").chords, on: .mac))
        #expect(throws: KeymapError.self) { try KeySequence(chords: []) }
        for input in ["", "   ", "ctrl+k, ctrl+s", "ctrl+k, ctrl+,", "mod+k,mod+c", "ctrl+k, ", "ctrl+k, , ctrl+s"] {
            #expect(throws: KeymapError.self) { try KeySequence.parse(input) }
        }
    }

    @Test func alternativesRoundTrip() throws {
        for input in ["", "  ", "NONE", "None", " none "] {
            let bindings = try KeyBindings.parse(input)
            #expect(bindings.isEmpty && bindings.first == nil)
            #expect(bindings.label(on: .mac) == "")
            #expect(bindings.keycaps(on: .linux).isEmpty)
            #expect(bindings.description == "none")
        }
        let examples = [
            ("ctrl+,", "ctrl+comma"), ("mod+,", "mod+comma"), ("shift+,", "shift+comma"),
            ("mod+shift+,", "mod+shift+comma"), ("CTRL + , , SHIFT + ,", "ctrl+comma, shift+comma"),
            ("ctrl+,, ctrl+.", "ctrl+comma, ctrl+."), ("ctrl+, ctrl+k, alt+,", "ctrl+comma ctrl+k, alt+comma"),
            ("mod++, mod+-", "mod+plus, mod+-"), ("mod + +, mod + ,", "mod+plus, mod+comma"),
            ("+, -", "plus, -"), ("g +, h", "g plus, h"), ("comma, mod+shift+comma", "comma, mod+shift+comma"),
            ("mod+k,mod+c", "mod+k, mod+c"), ("alt+ü, ctrl+ö", "alt+ü, ctrl+ö"),
            ("mod+k mod+c,mod+shift+c,g c c", "mod+k mod+c, mod+shift+c, g c c"),
        ]
        for (input, canonical) in examples {
            let parsed = try KeyBindings.parse(input)
            #expect(parsed.description == canonical)
            let roundTrip = try KeyBindings.parse(parsed.description)
            #expect(parsed == roundTrip)
        }
        #expect(KeyBindings("mod+k mod+c, mod+shift+c").keycaps(on: .mac) == ["⌘K", "⌘C"])
        #expect(try Chord.parseList("ctrl+,, ctrl+.").map(\.canonicalString) == ["ctrl+comma", "ctrl+."])
        #expect(try Chord.parse("++").canonicalString == "plus")
        #expect(try Chord.parseList("mod + +, mod+-").map(\.canonicalString) == ["mod+plus", "mod+-"])
    }

    @Test func rejectMalformedUserPreferences() {
        for input in [",", ", ctrl+k", "ctrl+k,", "ctrl+k, ", "ctrl+k, , ctrl+s", "ctrl+,,",
                      "ctrl+k, none", "foo+,", "ctrl, alt", "mod+k+,", "mod+k++,", "+k", "ctrl+,k",
                      "mod++k", "ctrl+", "ctrl+🇨🇦"] {
            #expect(throws: KeymapError.self) { try KeyBindings.parse(input) }
        }
        #expect(throws: KeymapError.self) { try Keymap().tryBindAlternatives("none", when: "Editor &&", "cmd") }
        #expect(throws: KeymapError.self) { try Keymap().tryBind("ctrl+", "invalid") }
    }

    @Test func predicatesAndInheritedScopes() throws {
        let outer = root.withTag("Editor").withKV("mode", "insert").withKV("lang", "rust")
        let pane = KeyContext().withKV("mode", "normal").withTag("FocusedPane")
        let search = KeyContext().withUnsetTag("Editor").withTag("Search").withKV("lang", "swift")
        let resolved = KeyContext.resolve([search, pane, outer])
        #expect(resolved.tags == ["Search", "FocusedPane", "Workspace"])
        #expect(resolved.get("lang") == "swift" && resolved.get("mode") == "normal")
        #expect(!resolved.hasTag("Editor"))
        var context = editor.withKV("title", "hello world").withKV("off", "false").withKV("empty", "")
        context.merge(from: KeyContext().withTag(" Project ").withTag("   ").withKV(" quote ", #"a "b""#))
        #expect(context.hasTag("Project") && !context.hasTag(""))
        for spec in ["Editor && mode == normal && !readonly", "Editor || Terminal && mode == insert",
                     #"title == "hello world""#, "mode != 'insert'", "mode", "!!Editor", "true && !false",
                     #"quote == 'a "b"'"#, "Editor && !(Terminal || readonly)", "unknown != value"] {
            let p = try KeyPredicate.parse(spec)
            #expect(context.matches(p))
            #expect(try KeyPredicate.parse(p.description) == p)
        }
        for spec in ["(Editor || Terminal) && mode == insert", "off", "empty", "false", "unknown"] {
            #expect(!context.matches(KeyPredicate(spec)))
        }
        for spec in ["", "   ", "Editor &&", "&& Editor", "(Editor", "Editor)", "mode ==",
                     #"a == "unterminated"#, String(repeating: "!", count: 65) + "Editor",
                     String(repeating: "(", count: 80) + "Editor" + String(repeating: ")", count: 80)] {
            #expect(throws: KeymapError.self) { try KeyPredicate.parse(spec) }
        }
        #expect(try KeyPredicate.parse(String(repeating: "!", count: 64) + "Editor").matches(context))
    }

    @Test func precedenceOverridePriorityAndUnbind() {
        let resolved = KeyContext.resolve([editor, root])
        let map = Keymap().platform(.linux)
            .bind("ctrl+s", "global.save")
            .bind("ctrl+s", when: "Editor", "editor.save")
            .bind("ctrl+s", when: "Workspace", "workspace.save")
            .bind("ctrl+s", when: "Editor && mode == normal", Save.self)
            .bind("ctrl+s", when: "Editor && mode == normal", "user.save")
            .withBinding(KeyBinding(KeySequence("ctrl+s"), action: "urgent.save").priority(10))
        let result = map.matchStrokes([ctrl("s")], resolved: resolved, rootToLeaf: [root, editor])
        #expect(result.exact == ["urgent.save", "user.save", Save.id, "editor.save", "workspace.save", "global.save"])
        #expect(!result.hasLongerPrefix)
        let unbound = Keymap().bind("ctrl+k ctrl+s", when: "Editor", Save.self)
            .unbind("ctrl+k ctrl+s", when: "Editor && mode == normal")
        #expect(!unbound.matchStrokes([ctrl("k")], resolved: resolved).hasLongerPrefix)
        let block = map.unbind("ctrl+s", when: "Editor && mode == normal")
        let disabled = block.matchStrokes([ctrl("s")], resolved: resolved, rootToLeaf: [root, editor])
        #expect(disabled.exact[0] == "urgent.save" && disabled.exact[1] == nil)
        #expect(map.chordTimeout(.zero).timeout == .seconds(1))
        #expect(map.chordTimeout(.milliseconds(750)).timeoutSeconds == 0.75)
    }

    @Test func continuationOrderAndConflicts() {
        let map = Keymap().platform(.linux)
            .bind("ctrl+k", "prefix")
            .bind("mod+k", "prefix")
            .bind("ctrl+k ctrl+c", "comment")
            .bind("ctrl+k ctrl+c ctrl+u", "uncomment")
            .bind("ctrl+k ctrl+s", "save")
            .bind("ctrl+k ctrl+c", when: "Editor", "editor.comment")
            .unbind("ctrl+k ctrl+s", when: "Editor")
        let prefix = KeySequence("ctrl+k").chords
        #expect(map.continuations([]).isEmpty)
        let next = map.continuations(prefix, context: editor)
        #expect(next.map(\.action) == ["editor.comment"] && next.first?.hasMore == true)
        #expect(map.continuations(prefix, context: root).map(\.action) == ["comment", "save"])
        var machine = ChordMachine()
        let k = BufferedKey(ctrl("k").event, chord: prefix[0])
        machine.step(.buffer(key: k, hasExactMatch: true, scope: PendingScope(), now: 1, timeoutSeconds: 2))
        #expect(map.pendingContinuations(machine, context: editor) == next)
        let possible = map.detectConflicts()
        #expect(!possible.contains { $0.first == 0 && $0.second == 1 })
        #expect(possible.contains { $0.first == 0 && $0.second == 2 && $0.kind == .prefixOfSecond })
        #expect(possible.contains { $0.first == 2 && $0.second == 5 && !$0.isPrefix })
        #expect(possible.contains { $0.first == 3 && $0.second == 5 && $0.kind == .prefixOfFirst })
        #expect(!map.detectConflicts(in: editor).contains { $0.first == 4 || $0.second == 4 })
        #expect(!map.detectConflicts(in: root).contains { $0.first == 5 || $0.second == 5 })
        let clear = Keymap().bind("ctrl+k", "kill").unbind("ctrl+k").bind("ctrl+k ctrl+c", "comment")
        #expect(clear.detectConflicts().isEmpty)
    }

    @Test func labelsAndReplacementPreserveTheOriginalScope() {
        let palette = Keymap().platform(.mac).bindAlternatives("mod+k, mod+shift+p, mod+alt+p", "palette")
        #expect(palette.shortcutLabel("palette") == "⌘K")
        let first = palette.unbind("mod+k")
        #expect(first.shortcutLabel("palette") == "⇧⌘P")
        #expect(first.unbind("mod+shift+p").shortcutLabel("palette") == "⌥⌘P")
        #expect(palette.bindAlternatives("mod+p, mod+o", "palette").shortcutLabel("palette") == "⌘P")
        var scoped = Keymap().platform(.linux)
            .withBinding(KeyBinding(KeySequence("mod+s"), action: Save.id).when(KeyPredicate("Editor"))
                .platform(.linux).priority(5))
            .bind("mod+q", "app.quit")
        scoped.replaceActionBindings(Save.id, with: KeyBindings("mod+shift+s, mod+alt+s"))
        let replacements = scoped.bindings(for: Save.id)
        #expect(replacements.count == 2)
        #expect(replacements.allSatisfy { $0.priorityValue == 5 && $0.targetPlatform == .linux })
        #expect(scoped.shortcutLabel(Save.id) == nil)
        #expect(scoped.shortcutLabel(Save.id, context: editor) == "Ctrl+Shift+S")
        scoped.replaceActionBindings(Save.id, with: KeyBindings("mod+w, mod+e")) { $0.when(KeyPredicate("Workspace")) }
        #expect(scoped.shortcutLabel(Save.id, context: editor) == nil)
        #expect(scoped.shortcutLabel(Save.id, context: root) == "Ctrl+W")
        scoped.replaceActionBindings(Save.id, with: KeyBindings("none"))
        #expect(scoped.bindings(for: Save.id).isEmpty && scoped.count == 1)
    }

    @Test func ordinaryTextSuppressionOnlyAppliesAtTheStartOfASequence() throws {
        for spec in ["a", "g", "shift+a", "space", "shift+space", "comma", "shift+,", "plus", "1", "/"] {
            #expect(try Chord.parse(spec).typesCharacter)
        }
        for spec in ["tab", "shift+tab", "escape", "enter", "backspace", "delete", "left",
                     "f1", "f12", "mod+k", "ctrl+k", "alt+k", "hyper+k", "super+k"] {
            #expect(try !Chord.parse(spec).typesCharacter)
        }
        let map = Keymap().bind("g c", "plain").bind("ctrl+k c", "command")
        let c = StrokeRef(KeyEvent(key: .text("c")))
        let g = StrokeRef(KeyEvent(key: .text("g")))
        #expect(!map.matchStrokes([g], suppressFirst: \.typesCharacter).hasLongerPrefix)
        #expect(map.matchStrokes([ctrl("k")], suppressFirst: \.typesCharacter).hasLongerPrefix)
        #expect(map.matchStrokes([ctrl("k"), c], suppressFirst: \.typesCharacter).exact == ["command"])
    }

    @Test func controlLettersDoNotAliasNamedKeysAndLayoutFallbackRespectsRemaps() throws {
        for n in UInt8(1)...26 {
            let c = Character(UnicodeScalar(n))
            let expected = Character(UnicodeScalar(n + 96))
            for platform in [KeyPlatform.mac, .windows, .linux] {
                for key in [Key.text(String(c)), .command(c)] {
                    let event = KeyEvent(key: key, mods: Mods(ctrl: true))
                    #expect(foldCtrlChar(event, on: platform) == expected)
                    #expect(try Chord.parse("ctrl+" + String(expected)).matches(event, on: platform))
                }
            }
        }
        for key in [Key.enter, .tab, .delete, .backspace, .escape, .text("ab")] {
            #expect(foldCtrlChar(KeyEvent(key: key, mods: Mods(ctrl: true))) == nil)
        }
        let cmd = KeyEvent(key: .text("\u{12}"), mods: Mods(cmd: true))
        #expect(foldCtrlChar(cmd, on: .mac) == nil)
        #expect(foldCtrlChar(cmd, on: .linux) == "r")
        let stroke = KeyEvent(key: .text("й"), mods: Mods(ctrl: true))
        let q = try Chord.parse("ctrl+q")
        #expect(StrokeRef(stroke, physicalKey: .keyQ).matches(q, on: .windows))
        #expect(!StrokeRef(stroke, keyBase: "a", physicalKey: .keyQ).matches(q, on: .windows))
        #expect(StrokeRef(stroke, keyBase: "q", physicalKey: .keyA).matches(q, on: .windows))
        let comma = try Chord.parse("comma")
        let shifted = KeyEvent(key: .text(","), mods: Mods(shift: true))
        #expect(!StrokeRef(shifted, keyBase: ",").matches(comma, on: .linux))
        #expect(StrokeRef(shifted, keyBase: ".").matches(comma, on: .linux))
    }
}

extension KeymapTests {
    @Test func scopedBindingsPreservePrecedenceWhenReboundAndUnbound() {
        let local = KeyBinding(KeySequence("ctrl+p"), action: "local")
        let outer = KeyBinding(KeySequence("ctrl+comma"), action: "settings")
            .when(KeyPredicate("Workspace")).scope(.windowFallback)
        #expect(local.actionScope == .focusLocal)
        #expect(KeyBinding.unbind(local.sequence).actionScope == .focusLocal)
        var map = Keymap().platform(.linux).withBinding(local)
        #expect(!map.hasWindowFallback)
        map = map.withBinding(outer)
        #expect(map.hasWindowFallback)
        func matches(_ c: Character, _ scope: ActionScope) -> [String?] {
            map.matchStrokes([ctrl(c)], resolved: root, rootToLeaf: [root], scope: scope).exact
        }
        #expect(matches("p", .focusLocal) == ["local"])
        #expect(matches(",", .focusLocal).isEmpty)
        #expect(matches("p", .windowFallback).isEmpty)
        #expect(matches(",", .windowFallback) == ["settings"])
        map.replaceActionBindings("settings", with: KeyBindings("ctrl+."))
        #expect(map.bindings(for: "settings").map(\.actionScope) == [.windowFallback])
        #expect(matches(",", .windowFallback).isEmpty)
        #expect(matches(".", .windowFallback) == ["settings"])
        // In both scopes, rank the context predicate before the registration order.
        map = map.unbind("ctrl+.")
        #expect(matches(".", .windowFallback) == ["settings", nil])
        map = map.unbind("ctrl+.", when: "Workspace")
        #expect(matches(".", .windowFallback).first == .some(nil))
    }
}
