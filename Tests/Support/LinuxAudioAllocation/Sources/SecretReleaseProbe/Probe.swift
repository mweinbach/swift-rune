// crates/rune/src/tooling/test_alloc.rs and el/text/secret_tests.rs.
// Link the allocator only into the standalone probe, never into Rune.
import CAllocationCounter
import Rune
#if os(Linux) && canImport(Glibc)
import Glibc
#endif

@main
struct SecretReleaseProbe {
    static func main() {
        #if os(Linux) && canImport(Glibc)
        guard rune_probe_allocation_counter_available() != 0 else {
            print("Skipped release checks on non-glibc Linux")
            return
        }
        checkAllocator()
        checkSecretString()
        checkInputStorage()
        releaseLabelOnScopeExit()
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        checkEdit()
        watchEditOnScopeExit()
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        checkEditorStorage()
        checkFocusRefresh()
        print("Allocation, secret release and secure editing checks passed.")
        #else
        print("Skipped release checks outside glibc Linux")
        #endif
    }

    #if os(Linux) && canImport(Glibc)
    private static func checkAllocator() {
        rune_probe_heap_begin()
        let ptr = malloc(512)!
        memset(ptr, 0x42, 512)
        let allocated = rune_probe_heap_snapshot()
        rune_probe_watch_release(ptr, 512)
        let resized = realloc(ptr, 8192)!
        let dirty = rune_probe_end_watch()
        let expanded = rune_probe_heap_snapshot()
        memset(resized, 0, 8192)
        rune_probe_watch_release(resized, 8192)
        free(resized)
        let clean = rune_probe_end_watch()
        let final = rune_probe_heap_end()
        precondition(dirty == RUNE_PROBE_DIRTY && clean == RUNE_PROBE_ZEROED)
        precondition(allocated.allocations == 1 && allocated.live >= 512)
        precondition(expanded.allocations == 2 && expanded.live >= 8192)
        precondition(final.live == 0 && final.peak == expanded.live)
    }

    private static func watch(_ value: SecretString) {
        let capacity = value.capacity
        precondition(capacity > 0)
        // All bytes up to capacity are initialized by SecretString.
        value.withUTF8 { rune_probe_watch_release($0.baseAddress, capacity) }
    }

    @inline(never)
    private static func releaseOnScopeExit() {
        let value = SecretString("local-only fixture")
        let extra = String(repeating: "X", count: value.capacity + 64)
        watch(value)
        value.pushStr(extra)
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        watch(value)
        value.replaceRange(4..<value.len, with: "")
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        precondition(value.ctEqStr("loca"))
        watch(value)
        value.replaceStr("a fresh replacement beyond the shrunken allocation")
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        watch(value)
        withExtendedLifetime(value) {}
    }

    private static func checkSecretString() {
        releaseOnScopeExit()
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)

        let value = SecretString(capacity: 64)
        value.pushStr(String(repeating: "x", count: 64))
        watch(value)
        value.replaceStr("new")
        precondition(rune_probe_end_watch() == RUNE_PROBE_NOT_RELEASED)
        precondition(value.ctEqStr("new"))
        watch(value)
        value.reserve(512)
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        watch(value)
        value.replaceRange(1..<2, with: "o")
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        precondition(value.ctEqStr("now"))
        watch(value)
        let next = value.take()
        precondition(rune_probe_end_watch() == RUNE_PROBE_NOT_RELEASED)
        precondition(value.isEmpty && next.ctEqStr("now"))
        watch(next)
        next.truncate(1)
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        watch(next)
        next.clearAndShrink()
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
    }

    private static func watch(_ input: SecretInput) {
        let capacity = input.capacity
        precondition(capacity > 0)
        input.withUTF8 { rune_probe_watch_release($0.baseAddress, capacity) }
    }

    @inline(never)
    private static func releaseFieldOnScopeExit(_ visibility: SecretVisibility) {
        let field = SecretInput("personal fixture").withVisibility(visibility)
        let extra = String(repeating: "•", count: field.capacity + 1)
        watch(field)
        field.insert(extra)
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        watch(field)
        field.replaceStr("tiny")
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        precondition(field.visibility == visibility && field.ctEqSecret(SecretString("tiny")))
        watch(field)
        field.clearAndHide()
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        precondition(field.capacity == 0 && !field.isRevealed)
        field.replaceStr("final storage")
        field.setVisibility(visibility)
        watch(field)
        withExtendedLifetime(field) {}
    }

    private static func checkInputStorage() {
        for visibility in [SecretVisibility.hidden, .revealed] {
            releaseFieldOnScopeExit(visibility)
            precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        }
    }

    @inline(never)
    private static func watchLabel(_ label: El<Void>, expecting text: String) {
        guard let content = label.textContent else { preconditionFailure("Missing label") }
        precondition(content.description == "<redacted>" && content.debugDescription == "<redacted>")
        content.withUTF8 {
            precondition(!$0.isEmpty && $0.elementsEqual(text.utf8))
            rune_probe_watch_release($0.baseAddress, $0.count)
        }
    }

    @inline(never)
    private static func releaseLabelOnScopeExit() {
        var label: El<Void> = text("secret").secure()
        watchLabel(label, expecting: "secret")
        label.plainText = nil
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)

        let original = String(repeating: "private 🔑", count: 12)
        label.plainText = original
        var duplicate = label
        watchLabel(label, expecting: original)
        label.plainText = "replacement"
        withExtendedLifetime(duplicate) {
            precondition(rune_probe_end_watch() == RUNE_PROBE_NOT_RELEASED)
        }
        watchLabel(duplicate, expecting: original)
        duplicate.plainText = nil
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)

        watchLabel(label, expecting: "replacement")
        withExtendedLifetime(label) {}
    }

    @inline(never)
    private static func watchEdit(_ edit: TextEdit, _ expected: String) {
        precondition(edit.isSecure)
        edit.withUTF8 { bytes in
            precondition(!bytes.isEmpty && bytes.elementsEqual(expected.utf8))
            rune_probe_watch_release(bytes.baseAddress, bytes.count)
        }
    }

    @inline(never)
    private static func watchComposition(_ edit: TextEdit, _ expected: String) {
        let count = edit.withPreeditUTF8 { bytes in
            precondition(!bytes.isEmpty && bytes.elementsEqual(expected.utf8))
            rune_probe_watch_release(bytes.baseAddress, bytes.count)
            return bytes.count
        }
        precondition(count == expected.utf8.count)
    }

    @inline(never)
    private static func watchEditOnScopeExit() {
        var edit = TextEdit("短")
        edit.isSecure = true
        watchEdit(edit, "短")
        withExtendedLifetime(edit) {}
    }

    private static func checkEditorStorage() {
        let source = String(repeating: "caller 🔐", count: 12)
        var edit = TextEdit(source)
        edit.setPreedit("試験", cursor: 0..<6)
        watchComposition(edit, "試験")
        edit.setPreedit("second")
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        watchComposition(edit, "second")
        edit.cancelPreedit()
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        edit.setPreedit("committed")
        watchComposition(edit, "committed")
        edit.commitPreedit("!")
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        edit.setPreedit("vanishing")
        watchComposition(edit, "vanishing")
        edit.isSecure = true
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        precondition(edit.preedit == nil && edit.text == source + "!")
        var copy = edit
        watchEdit(edit, source + "!")
        edit.replaceText("next")
        withExtendedLifetime(copy) {
            precondition(rune_probe_end_watch() == RUNE_PROBE_NOT_RELEASED)
        }
        watchEdit(copy, source + "!")
        copy.clear()
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        watchEdit(edit, "next")
        edit.replaceUTF8Range(1..<3, with: "XY")
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        watchEdit(edit, "nXYt")
        edit.isSecure = false
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        precondition(edit.text == "nXYt" && source == String(repeating: "caller 🔐", count: 12))
    }

    // Swift editors are model lenses, so there is no second editable
    // String in the tree. Observe the backing across real focus changes.
    private static func checkFocusRefresh() {
        for authored in [true, false] {
            let runtime = Runtime(
                state: TextEdit("original", multiline: false), viewport: Vec2(240, 44), pixelScale: 1
            ) { _, _ in
                textInput(key: "entry", \TextEdit.self).singleLine()
                    .label("Password").secure(authored).size(240, 44)
            }
            if !authored { runtime.state.isSecure = true }
            _ = runtime.frame(at: 0)
            runtime.update(at: 0.1) { _, tx in tx.focus("entry") }
            _ = runtime.frame(at: 0.1)
            precondition(runtime.state.isSecure && runtime.state.focused)
            let longer = String(repeating: "new 🔑", count: 40)
            watchEdit(runtime.state, "original")
            runtime.update(at: 0.2) { state, tx in
                state.replaceText(longer)
                tx.blur()
            }
            _ = runtime.frame(at: 0.2)
            precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
            watchEdit(runtime.state, longer)
            runtime.update(at: 0.3) { state, tx in
                state.replaceText("tiny")
                tx.focus("entry")
            }
            _ = runtime.frame(at: 0.3)
            precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
            watchEdit(runtime.state, "tiny")
            runtime.update(at: 0.4) { state, tx in
                state.clear()
                tx.blur()
            }
            _ = runtime.frame(at: 0.4)
            precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
            precondition(runtime.state.withUTF8 { $0.isEmpty })
        }
    }

    private static func checkEdit() {
        var edit = TextEdit("ordinary")
        edit.setPreedit("preview", cursor: 1..<2)
        precondition(edit.preedit != nil)
        edit.isSecure = true
        precondition(edit.preedit == nil && edit.preeditClauses.isEmpty)
        edit.setPreedit("discard")
        edit.commitPreedit("ignored")
        precondition(edit.preedit == nil && edit.text == "ordinary")

        let field = SecretInput("abcdef")
        field.setSelection(anchor: 2, focus: 4)
        field.withUTF8 { rune_probe_watch_release($0.baseAddress, $0.count) }
        field.insert("XY")
        precondition(rune_probe_end_watch() == RUNE_PROBE_NOT_RELEASED)
        precondition(field.ctEqSecret(SecretString("abXYef")))
        field.setRevealed(true)
        field.ime(.commit("ignored"))
        precondition(field.ctEqSecret(SecretString("abXYef")))
        field.withUTF8 { rune_probe_watch_release($0.baseAddress, $0.count) }
        field.paste("a new and considerably longer value")
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        field.withUTF8 { rune_probe_watch_release($0.baseAddress, $0.count) }
        field.replace(SecretString("next"))
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        field.withUTF8 { rune_probe_watch_release($0.baseAddress, $0.count) }
        field.clearAndHide()
        precondition(rune_probe_end_watch() == RUNE_PROBE_ZEROED)
        precondition(field.capacity == 0 && !field.isRevealed)
    }
    #endif
}
