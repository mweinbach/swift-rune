import Testing
@testable import Rune
import RuneMotion

@Suite("Memo verification")
struct MemoVerificationParityTests {
    @Test func parsesEnvironmentAndClampsExplicitCadence() {
        for raw in ["", "0", "off", " FALSE ", "warn:0", "panic:0"] {
            #expect(MemoVerifyMode.parse(raw) == .off)
        }
        for raw in ["1", " yes ", "warn", "True", "nonsense", "warn:bad"] {
            #expect(MemoVerifyMode.parse(raw) == .WARN)
        }
        #expect(MemoVerifyMode.parse(" 3 ") == .warn(every: 3))
        #expect(MemoVerifyMode.parse(" WARN : 8 ") == .warnEvery(8))
        #expect(MemoVerifyMode.parse("panic:42") == .strictEvery(42))
        #expect(MemoVerifyMode.parse("Strict") == .STRICT)
        #expect(MemoVerifyMode.warnEvery(0) == .WARN)
        #expect(MemoVerifyMode.strictEvery(0) == .STRICT)
    }

    #if DEBUG
    private struct State {
        var message = "Hello"
        var version = 0
        var secret = false
    }

    private static func runtime() -> Runtime<State> {
        Runtime(state: State(), viewport: Vec2(320, 120), pixelScale: 1) { state, _ in
            memo("row", deps: state.version) {
                text(state.message).secure(state.secret)
            }
        }
    }

    @Test func verifiesOnlyHitsAndKeepsReusedTree() throws {
        let rt = Self.runtime()
        rt.verifyMemos(.WARN)
        _ = rt.frame(at: 0)
        rt.update { state, _ in state.message = "Bonjour" }
        _ = rt.frame(at: 0.02)
        let warnings = rt.staleMemoReuses()
        #expect(warnings.count == 1)
        let message = try #require(warnings.first)
        for token in ["\"row\"", "/row", "text", "Hello", "Bonjour"] {
            #expect(message.contains(token))
        }
        #expect(rt.flatNodes.first?.el.plainText == "Hello")
        rt.update { state, _ in state.message = "Hola" }
        _ = rt.frame(at: 0.04)
        #expect(rt.staleMemoReuses() == warnings)
        rt.clearStaleMemoReuses()
        rt.update { state, _ in state.version += 1 }
        _ = rt.frame(at: 0.06)
        #expect(rt.staleMemoReuses().isEmpty)
        #expect(rt.flatNodes.first?.el.plainText == "Hola")
    }

    @Test func sampledChecksAndCacheIsolation() throws {
        let cache = MemoCache()
        var builds = 0
        func subtree(_ message: String, revision: Int = 0) -> El<Void> {
            MemoScope.enter(cache: cache, envHash: 1) {
                memo("outer", deps: revision) {
                    builds += 1
                    return col().child(memo("inner", deps: 1) { text(message) })
                }
            }
        }
        cache.verification.setMode(.off)
        _ = subtree("old")
        _ = subtree("old")
        #expect(builds == 1)
        cache.verification.setMode(.warnEvery(3))
        _ = subtree("old")
        _ = subtree("new")
        _ = subtree("new")
        #expect(builds == 2)
        #expect(cache.verification.warnings.isEmpty)
        let reused = subtree("new")
        #expect(builds == 3)
        #expect(cache.builds == 2)
        #expect(reused.children.first?.plainText == "old")
        let message = try #require(cache.verification.warnings.first)
        for token in ["\"outer\"", "/outer/inner", "old", "new"] { #expect(message.contains(token)) }
        cache.verification.clear()
        let rebuilt = subtree("new", revision: 1)
        #expect(rebuilt.children.first?.plainText == "old")
        #expect(cache.builds == 3)
    }

    @Test func styleOpacityChildCountAndFormSemantics() {
        let original: El<State> = col().key("card").p(4).child(text("a"))
        func kind(_ next: El<State>) -> String? {
            MemoDifference.first(original, next, state: nil)?.kind
        }
        #expect(kind(original.p(8)) == "style")
        #expect(kind(original.opacity(0.4)) == "opacity")
        let diff = MemoDifference.first(original, original.child(text("b")).child(text("c")), state: nil)
        #expect(diff?.kind == "children")
        #expect(diff?.detail == "1 -> 3")
        let button: El<State> = el().key("btn").label("Okay").onClick { $0.version += 1 }
        let form = col().key("form").child(button)
        let disabled = MemoDifference.first(form, col().key("form").child(button.disabled()), state: nil)
        #expect(disabled?.path == "/form/btn")
        #expect(disabled?.kind == "disabled")
        #expect(MemoDifference.first(button, button.label("Go"), state: nil)?.kind == "label")
        func field(_ focused: Bool) -> El<State> {
            let lens = editAccess(get: { (_: State) in
                var edit = TextEdit("input")
                edit.focused = focused
                return edit
            }, set: { _, _ in })
            return textInput(key: "field", lens)
        }
        #expect(MemoDifference.first(field(false), field(true), state: State())?.kind == "input focus")
    }

    @Test func freshHandlersAndChangingLiveValuesDoNotInvalidateEquivalentTrees() {
        let live = LiveText("a")
        func build() -> El<State> {
            col().key("row").children([
                liveText(live).key("live").onClick { $0.version += 1 },
                el().key("empty"),
                text("same").onHover { _, _, _ in }
            ])
        }
        let before = build()
        _ = live.set("b")
        #expect(MemoDifference.first(before, build(), state: State()) == nil)
    }

    @Test func secureFieldWarningsNeverContainSecrets() throws {
        let rt = Self.runtime()
        rt.verifyMemos(.WARN)
        rt.update { state, _ in state.message = "alpha-secret-token"; state.secret = true }
        _ = rt.frame(at: 0)
        rt.update { state, _ in state.message = "beta-secret-token" }
        _ = rt.frame(at: 0.02)
        let message = try #require(rt.staleMemoReuses().first)
        #expect(message.contains("[redacted]"))
        #expect(!message.contains("alpha-secret-token"))
        #expect(!message.contains("beta-secret-token"))
    }

    @Test func threadOverrideAndDiagnosticsAreIndependentOfRuntimeOverride() {
        clearStaleMemoReuses()
        setVerifyMode(.WARN)
        defer {
            clearVerifyMode()
            clearStaleMemoReuses()
        }
        #expect(verifyMode() == .WARN)
        let silent = Self.runtime(), visible = Self.runtime()
        silent.verifyMemos(.off)
        for rt in [silent, visible] {
            _ = rt.frame(at: 0)
            rt.update { state, _ in state.message = "different" }
            _ = rt.frame(at: 0.01)
        }
        #expect(silent.staleMemoReuses().isEmpty)
        #expect(visible.staleMemoReuses().count == 1)
        #expect(staleMemoReuses() == visible.staleMemoReuses())
        clearStaleMemoReuses()
        #expect(visible.staleMemoReuses().count == 1)
    }

    #if os(macOS) || os(Linux)
    @Test func strictModeRejectsStaleReuse() async {
        await #expect(processExitsWith: .failure) {
            let rt = Self.runtime()
            rt.verifyMemos(.STRICT)
            _ = rt.frame(at: 0)
            rt.update { state, _ in state.message = "changed" }
            _ = rt.frame(at: 0.02)
        }
    }
    #endif
    #endif
}
