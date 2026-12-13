// crates/rune/src/tooling/{flags,args_tests}.rs
import Foundation
import Testing
@testable import Rune

@Suite("Tooling option metadata and process forwarding")
struct ToolingFlagRegistryTests {
    @Test func flagsAreUniqueAndHaveMatchingValueRules() {
        let all = toolingFlagsFor(devTooling: true)
        #expect(!all.isEmpty)
        #expect(ToolingArgs.flags() == toolingFlags())
        #expect(toolingFlagsFor(devTooling: false).isEmpty)
        let names = all.map(\.name)
        let short = all.compactMap(\.short)
        #expect(names.count == Set(names).count)
        #expect(short.count == Set(short).count)
        #expect(Set(names).isDisjoint(with: short))
        for flag in all {
            #expect(flag.name.hasPrefix("--") && flag.name.count > 2)
            #expect(ToolingArgs.flag(named: flag.name) == flag)
            #expect(!flag.description.isEmpty && !flag.description.contains("\n"))
            #expect(flag.description == flag.description.trimmingCharacters(in: .whitespacesAndNewlines))
            #expect(flag.repeatable == (flag.name == "--crop"))
            if let alias = flag.short {
                #expect(alias.hasPrefix("-") && alias.count == 2 && alias != "--")
                #expect(ToolingArgs.flag(named: alias) == flag)
            }
            if case .required = flag.value {
                #expect(throws: ToolingError.self, "\(flag.name) must consume a value") {
                    try ToolingArgs.parseChecked([flag.name])
                }
            }
            switch flag.value {
            case .required(let hint), .optional(let hint):
                #expect(!hint.isEmpty && hint == hint.trimmingCharacters(in: .whitespacesAndNewlines))
            case .none: break
            }
        }
        #expect(Set(RELAUNCH_DROPS).isSubset(of: Set(names)))
    }

    @Test func experimentalHelpIsGeneratedFromTheRegistry() throws {
        guard toolingDevEnabled() else { return }
        // The live background option is also experimental in flags.rs.
        let expected = [
            "--stage-only", "--seekable", "--video-fps", "--until-idle", "--max-duration",
            "--clip-out", "--json", "--list-stories", "--inspect-socket", "--inspect-background"
        ]
        let flags = ToolingArgs.flags()
        #expect(flags.filter(\.experimental).map(\.name) == expected)
        let sections = ToolingArgs.helpText().components(separatedBy: "Experimental flags (subject to change):")
        try #require(sections.count == 2)
        let lines = sections[1].split(separator: "\n").compactMap { line -> String? in
            guard let first = line.split(separator: " ").first, first.hasPrefix("--") else { return nil }
            return String(first)
        }
        #expect(lines == expected)
        for flag in flags {
            #expect(sections[flag.experimental ? 1 : 0].contains(flag.name))
            if flag.experimental { #expect(!sections[0].contains(flag.name)) }
        }
        #expect(sections[0].contains("--hot [PATH]"))
    }

    @Test func processOptOutPreservesUnparsedArgumentsAndExplicitFlags() throws {
        let cli = ["--size", "bad", "--help", "--other"]
        let off = ToolingArgs.parseProcessArgv(cli, devTooling: false)
        #expect(off.args.viewportOverride == nil)
        #expect(off.extra == cli)
        let on = ToolingArgs.parseProcessArgv(["--user", "--at", "0.25", "--size", "40x60", "tail"], devTooling: true)
        #expect(on.extra == ["--user", "tail"])
        #expect(on.args.atTime == 0.25)
        #expect(on.args.viewportOverride == Vec2(40, 60))
        let explicit = try ToolingArgs.parseChecked(["--cpu", "--dark", "--time-scale", "0.25", "--frames", "test-dir"])
        #expect(explicit.forceCPU && explicit.darkOverride == true)
        #expect(explicit.timeScale == 0.25 && explicit.framesDir == "test-dir")
        #expect(explicit.extraArgs.isEmpty)
    }

    @Test func floatingCountArgsAndMalformedValues() throws {
        let parsed = try ToolingArgs.parseChecked(["--frames", "3.95", "--cols", "0.1", "--every", "5.5",
                                                   "--duration", "auto", "--duration", "2"])
        #expect(parsed.frameCount == 3)
        #expect(parsed.stripCols == 1 && parsed.stripEvery == 5)
        #expect(parsed.durationOverride == 2 && !parsed.durationAuto)
        for name in ["--at", "--start", "--duration", "--cols", "--every", "--time-scale", "--fps"] {
            for invalid in ["NaN", "+inf", "bad"] {
                #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked([name, invalid]) }
            }
        }
        for name in ["--at", "--start"] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked([name, "mark:"]) }
        }
    }
}
