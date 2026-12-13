import Testing
import RuneKit
import RuneKitCore
import RuneHeadless

@Suite("Kit imports share canonical definitions")
struct ModuleIdentityTests {
    @Test func sharedTypes() {
        #expect(ObjectIdentifier(RuneKitCore.Kit.self) == ObjectIdentifier(RuneKit.Kit.self))
        #if !RuneKitCoreOnly || RuneKitCodeEditor
        #expect(ObjectIdentifier(RuneKitCore.CodeEditor<Void>.self) == ObjectIdentifier(RuneKit.CodeEditor<Void>.self))
        #endif
        #expect(ObjectIdentifier(RuneHeadless.Button<Int>.self) == ObjectIdentifier(RuneKit.Headless.Button<Int>.self))
        #expect(ObjectIdentifier(RuneHeadless.Popover<Void>.self) == ObjectIdentifier(RuneKit.Headless.Popover<Void>.self))
        #expect(ObjectIdentifier(RuneHeadless.MarkdownSlots<Int>.self) == ObjectIdentifier(RuneKit.Headless.MarkdownSlots<Int>.self))
        #expect(ObjectIdentifier(RuneHeadless.MarkdownTaskState.self) == ObjectIdentifier(RuneKit.MarkdownTaskBoxState.self))
        let theme: RuneKitCore.Kit = RuneKit.Kit.neutral(dark: true)
        _ = RuneKitCore.Button<Int>("Save").build(theme)
    }
}
