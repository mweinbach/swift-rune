import Testing
@testable import Rune

@Suite("Raw process and per-run application arguments")
struct ExtraArgumentsTests {
    #if os(macOS) || os(Linux) || os(Windows)
    @Test func verbatimArgumentsSurviveParsersAndNestedStartupScopes() async throws {
        await #expect(processExitsWith: .success) {
            let raw = ["--server", "http://127.0.0.1:4096", "--theme", "dark", "--help", "e\u{301}", ""]
            _ = extraArgs() // Inspecting process argv before startup must not claim the slot.
            setExtraArgs(raw)
            ToolingProcessArgs.setExtraArgs(["--ignored"])
            let parsed = ToolingProcessArgs.parseSplit(["--fps", "30", "--app-arg"])
            precondition(parsed.extra == ["--app-arg"])
            precondition(extraArgs().elementsEqual(raw, by: { $0.utf8.elementsEqual($1.utf8) }))
            let scoped = StartupScope(ToolingArgs.parse(["--scoped"]))
            scoped.run {
                precondition(extraArgs() == ["--scoped"])
                StartupScope(ToolingArgs.parse(["--nested"])).run {
                    precondition(extraArgs() == ["--nested"])
                }
                precondition(extraArgs() == ["--scoped"])
            }
            precondition(extraArgs() == raw)
        }
    }

    @Test func publishingAnEmptyArrayAlsoClaimsTheSlot() async {
        await #expect(processExitsWith: .success) {
            setExtraArgs([])
            setExtraArgs(["--another"])
            precondition(extraArgs().isEmpty)
        }
    }

    @Test func explicitPublicationOutlivesPlainSwiftRunReports() async {
        await #expect(processExitsWith: .success) {
            ToolingProcessArgs.setProcessExtra(["first-run"])
            ToolingProcessArgs.setProcessExtra(["second-run"])
            precondition(extraArgs() == ["second-run"])
            setExtraArgs(["--help", "raw"])
            ToolingProcessArgs.setProcessExtra(["third-run"])
            setExtraArgs(["ignored"])
            precondition(extraArgs() == ["--help", "raw"])
        }
    }
    #endif

    #if os(WASI) && !RUNE_TOOLING
    @Test func webBuildWithoutToolingPassesEveryArgumentThrough() throws {
        let argv = ["--snap", "screen.png", "--fps", "invalid", "--help", "-h", "--scene=demo"]
        let args = try ToolingArgs.parseChecked(argv)
        #expect(args.extraArgs == argv)
        #expect(!args.isHeadlessRequested && args.snapPath == nil && args.fps == 60)
        #expect(ToolingArgs.flags().isEmpty && flags().isEmpty)
        #expect(ToolingProcessArgs.parseSplit(argv).extra == argv)
    }
    #endif
}
