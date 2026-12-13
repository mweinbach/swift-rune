import Foundation
import Testing
@testable import RunePsychoScript

// Produced by scripts/precompile-psychoscript.py with Rune 984b42e3 and
// PsychoScript 4afd35dc. The fixtures are embedded so tests run offline.
@Suite("Portable PSBC v3 with source omitted")
struct StrippedModuleTests {
    #if RunePsychoScriptRuntimeOnly
    @Test func onlyPrecompiledModulesAreAccepted() throws {
        for name in ["init.js", "init.ts", "init.tsx", "init.jsx"] {
            do {
                _ = try Sources().with(name, "return 1").compile()
                Issue.record("runtime-only build compiled source")
            } catch let error as ScriptError {
                #expect(error.kind == .syntax)
                #expect(error.message.contains("runtime JS compilation is disabled"))
            }
        }
        #expect(throws: ScriptError.self) { try precompileModule("init.js", "return true") }
    }
    #endif

    @Test func upstreamTypeScriptRetainsNamesButHidesFunctionText() throws {
        // rune-psychoscript/src/sources_tests.rs
        // precompile_module_stripped_omits_source_preserves_stacks_and_executes
        let bytes = try fixture("""
            UFNCQwMAAACbaQhh4WcD3NLOX7AJcpUnB2luaXQudHMABGdyZXF1aXJlbW9kdWxlZXhwb3J0c2Jvb21kZXNjcmliZW5zdHJpcHBl
            ZC1ib29teHZhbHVlPV9fZXNNb2R1bGVpbnB1dGJhc2Vjb21wdXRlZm5Tb3VyY2Vuby1lcnJvcmVkZWZhdWx0EQcGBwQIAQ0BBgoF
            BAcICAEHDvkC+gL7AvwC/QL+AoADggODA4QDhQOGA4gDiQMAAwX/AgWBAwWHAwACPn8ABxoAAAAQAAAABIcGjAeMEA8AAAAA/AEB
            AQEAAAAACw4AfgcABxkABw0AigGSDgCMB4zUAQA2BxQTC2YNAAABBQVFcnJvcgD9AQEBAQAAAAAHDQEOAHJzAowHjMwDEgARDQAA
            AACDAgEBAQAAAAAFowCCAqQujAeMsgUADQAAAACEAgAAAAAAAAEABAYWADENiACMB4yyBgAADQAAAQIRZGVzY3JpYmUudG9TdHJp
            bmcAEwAAAgAAAAEAAxeTDRYABwwCiAEBDQIQAJUOAIyVehUQARkBB6MBE4ITDgGIAYwHjKYHJAAKCQA4DQAAAAAAAIoBAA4ALDkN
            AAACBARib29tEwZTdHJpbmcBEMcExgQaAwMFAAAAABYSAxIEhwEVA4cCFQQOAgkmgAIBDgJJA4cDNoMChwQ2hAKHBTYTJoYCAQeM
            EAAAAAAA3gMqKQA2JBoNpgEPkgEJzQIAAAAAAA==
            """)
        let sources = Sources().withPSBC("init.ts", bytes)
        let bundle = try sources.compile()
        let script = Script("stripped", sources, options: ScriptOptions().withUI(false))
        #expect(script.error == nil)
        #expect(try script.query("compute", [["base": 19]]) == 42)
        #expect(try script.query("fnSource").asStr?.contains("[native code]") == true)
        let trace = try #require(try script.query("stack").asStr)
        #expect(trace.contains("Error: stripped-boom"))
        #expect(trace.contains("boom (init.ts:"))
        #expect(trace.contains("stack (init.ts:"))
        #expect(bundle.compiledModuleCount == 1)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("return input.base"))
    }

    @Test func strippedEntryCanRequireAStrippedDependencyAndReload() throws {
        // import {add} from "./lib/add"; return { value: add(17,25) };
        let entry = try fixture("""
            UFNCQwMAAACbaQhh4WcD3FO9hfxs8rFmB2luaXQudHMABCFyZXF1aXJlbW9kdWxlZXhwb3J0c19fbTAuL2xpYi9hZGQFBwYHBAkE
            +QL6AvsC/AIAAQX9AgAAAAIaAAAAEAAAAASHAYwHjBAPAAAAABoDAwUAAAAAFQsQAwsQBA4ABw0AiAEQA6MD5QEQBEkBDgQHDCIM
            MogCNguMB4wQAAAAfgAQDw1GCy4SAAgGDQ0RAAACBwdyZXF1aXJlEANhZGQA
            """)
        // export function add(a:number, b:number):number { return a + b; }
        let math = try fixture("""
            UFNCQwMAAACbaQhh4WcD3P5EiIggjQ7TCmxpYi9hZGQudHMABCByZXF1aXJlbW9kdWxlZXhwb3J0c2FiX19lc01vZHVsZQYHBgcB
            AQoG+QL6AvsC/AL9Av4CAAAAAAADGgAAABAAAAAEhwKMB4wQDwAAAADlAQICAgAAAAAEZgAAAYwHjOQBDQAAAAAaAwMEAAAAAAuH
            ARADDgIJJv4BAQ8CAyblAQEHjBAA5gEqKQA2AAAAAAAA
            """)
        let sources = Sources().withPSBC("init.ts", entry).withPSBC("lib/add.ts", math)
        let bundle = try sources.compileLazy()
        #expect(bundle.compiledModuleCount == 1)
        for _ in 0..<2 {
            let ctx = try Session().context
            #expect(ScriptData.fromVal(ctx, try ctx.evalEntry(bundle)) == ["value": 42])
            #expect(bundle.cachedModuleCount == 0)
        }
        #expect(throws: ScriptError.self) { try Sources().withPSBC("init.js", entry).compile() }
    }

    @Test func independentlyCompiledLanguageFeatures() throws {
        // Class fields, a derived constructor, super and default parameters.
        try check("classes.js", """
            UFNCQwMAAACbaQhh4WcD3PlJEWhkk2NyCmNsYXNzZXMuanMABFRyZXF1aXJlbW9kdWxlZXhwb3J0c0Jhc2VDb3VudGVyY3hhZGp1
            c3R5PGluc3RhbmNlX21lbWJlcnNfaW5pdGlhbGl6ZXI+aW5pdGlhbGRlcml2ZWQMBwYHBAcBAQYBHgcHDPkC+gL7AvwC/QL+Av8C
            gAOBA4IDgwOEAwAAAAAACBoAAAAQAAAABIcHjAeMEA8AAAAA/AEBAAIAAQAADwsQAQ4AhAYBDBQQASEOASb/AQEHIUcAjFgANgAA
            BAMODg0AAwAAAAAAGgAAAAAAAAAGISX/AaQCjAeM1gEAAA0AAAAA/QEAAALAAgAAEyEQABIBCxUBJABA/////w8AEwFBAhUBAj4B
            AQcTAUcBjPABAAAAAAAAAAAAAAAAAAAAAAAAAAAaAAAAAAAAAApGIUILAYgAISWAAlGMB4zmAgAAABwAGw0AAAAAGgEBAQAAAAAJ
            IQIv/wEOAFEm/wEBB4yyAwAAEA8AAAAAAACCAgAAAAAAAAAGIQwISIACAAEHjPABTA09AAAAABoDAwgAAAAAOAsQAwsQBAsQBRIG
            CxUGhwE7AIcCPAsAAQIVBhADEgcLFQcOA4cDOwGHBDwLAIcFPOUBAIcGPQECFQcQBA4EBwwiigEQBQ4FMeUBDASIAQEOAUkCDgUx
            C4gANoMCDwUDNTaEAib7AQEHjBAAAAAAAEgAAAAAYABfAAAAmAEAACwrLCoAXgCzAQAAAAAA9gEHGBcDJgAMCwAUHhIAAA82AA9F
            AAAAAyQHQ291bnRlcikFYy5hZGQvB2MudmFsdWUA
            """, ["initial": 24, "derived": true])
        // Captured state, object rest, array destructuring, rest arguments.
        try check("closures.js", """
            UFNCQwMAAACbaQhh4WcD3LeK9wq/KeiVC2Nsb3N1cmVzLmpzAAQ4cmVxdWlyZW1vZHVsZWV4cG9ydHNtYWtlY3JvdGhlcmFic3Rl
            cHhuZ2V0IHZhbHVlYWRkYWZ0ZXIPBwYHBAEBBQEBBAEBCQMFDvkC+gL7AvwC/QL+Av8CgAOBA4IDgwOEA4UDhwMAAQWGAwAAAAYa
            AAAAEAAAAASHBYwHjBAPAAAAAOUBAAAFQAAAAgACAAEdJAAQAAsQAQ4AlgIAlBWXAhMQARcAgwIXAYICZwIBUQIXAIMCARgAAXoH
            lXoZEASgAg4EkhcAgwKMB4zAAQAOAB4dAAAAIgYABQAAAAAAAAAAAAAAACINAAAAAIUCAAAAAAAAAQACBBcAgwKMB4zAAg0AAAAA
            /AEBAAMAAAAAERIBEgIOAIQGAQwEFQEMABUCSQKHATblAYcCOAsAjAeMEABkAAAKCSYDIAoFchFxAAAAABoBAQEEAAABAAQFFwD9
            ATHlAQ4AiAGMmgMADAsFAQMFYy5hZGQAGgMDDQAAAABDEgQLEAULEAYLEAcLEAgLEAmHAxADDgMHiAAVBAwCDAQMBkoDMXOHBIgB
            EAUTBE8CLeUBEAYNAE4BEAcOBZYKAZQtnQoQCJ0KAZ0KEAmVnwp6MRAMoAoODJIOAUkEDgg2gAIOCTaBAqMHCzb9AQ4GBwwKDBSI
            AjaGAib7AQEHjBAAAAAAAAAAAAAAAADMAgAAAyYEBAkAGBcDYh0CAAAIAAA0DQACAAEACAAHAAAAAAAAFB4CAAQACAMoAAgECwtD
            AAAAAg8EbWFrZT0DYWRkAA==
            """, ["after": 42, "c": 12, "a": 2, "b": 12])
        // Generator delegation, spread, arrow closures and a counted loop.
        try check("iter.js", """
            UFNCQwMAAACbaQhh4WcD3Cp/CGp2Rj4fB2l0ZXIuanMABFtyZXF1aXJlbW9kdWxlZXhwb3J0c29kZG5pVGhlIGRlbGVnYXRlZCBp
            dGVyYXRvciBkb2VzIG5vdCBwcm92aWRlIGEgdGhyb3coKSBtZXRob2QuaXRlbXNyZXN0CQcGBwMBATkFBAj5AvoC+wL8Av0C/gKA
            A4EDAAEF/wIAAAAFGgAAABAAAAAEhwSMB4wQDwAAAAD8AQEBAgIAAAANjQsQAQwCEAF/AQsOAZAJjHYBBHoFB4wQdAAUAwgeCwAJ
            AAAAAADnAQAAAgIAAAEAAxuNFgAHDBKIAZYAAgeYAAAAmRUAkQd6EZgAAQ6ZFQF6CQGfAB0AmAACFJkUAnoJjAEMFJAZjAeMEOYB
            AAgHDQAAAAAAAAAAAAAAAAAAAAAqCwAAAAEEA29kZAAaAQEBBAAAAAJmAgAAjJYDBQAAGgMDBQAAAAAdEgOHARUDhwIQBA4BSQJK
            AA4EB4gATDb/AUoADAJLEwMHDAyIAUwxc4cDiAE2gAIm+wEBB4wQAAAAAI4CHg4IAAAFDS4CAQwACAcFBSQjCUMAAAACCgNhbGwT
            A29kZAA=
            """, ["items": [1, 3, 5, 7, 10], "rest": [1, 1, 9, 25]])
        // Fused dot product, bigint and regexp.
        try check("math.js", """
            UFNCQwMAAACbaQhh4WcD3FSY8bHTocZtB21hdGguanMABC9yZXF1aXJlbW9kdWxlZXhwb3J0c2RvdHJ4eW5zdW1pYmlnZm9vaXRl
            c3RGT09yZRAHBgcDAQEBAQMBAwMBBAMCDfkC+gL7AvwC/QL+Av8CgAOBA4IDgwOGA4gDAAUAAAWEAwWFAwWHAwIAAQkRRGXawhjs
            eQIBAQEBAX8AAxoAAAAQAAAABIcCjAeMEA8AAAAA/AECAgUAAAAAFgsQAgsQA6MABBACDAAQAwsQBAwAEAR/hIAIEigAAAQoAAEE
            U3UDrYSACA0OA4wHjBAAAACAAQckBxAAFAMIIAoJCQ1CDQAAAAMNdngOe30RamYaAwMFAAAAACYLEASHARADDgMHDAQMCAwMSgMM
            EAwCDAZKA4gCEAQOAUkDDgQ2/QEZAAcNAA0BUYgBNoMCDQINA28xhAINBIgBNoUCJvsBAQeMEAAAAKQCAAoEBAkSBAQJFwMwHgIA
            DAAOLCsNB1AAAAAYFwVtAAAAAg4DZG90GQZTdHJpbmcA
            """, ["r": 38, "big": "45678912345678890002", "re": true])
        // Accessors, computed properties, spread, tagged templates, optional calls.
        try check("construction.js", """
            UFNCQwMAAACbaQhh4WcD3JR0isoJbyZuD2NvbnN0cnVjdGlvbi5qcwAEPHJlcXVpcmVtb2R1bGVleHBvcnRzaXRlbWt0YWdvYmpr
            ZXlsaW5lc2F4dnhvb2FicW5vbmVvcHRpb25hbBQHBgcEAQMDAwUBAQEBAQEBAQEECA/5AvoC+wL8Av0C/gL/AoADgQOCA4QDhQOG
            A4oDjAMABQWDAwWHAwWIAwWJAwWLAwAAAQIBiAMBiQMCiAOJAwUaAAAAEAAAAASHBIwHjBAPAAAAAP4BAgICAAAAAAujAIIBDAAn
            ZwABDgAMAidRjAeMxgEUEwAeDAsdDQAAAAICY20GcngaAAAAAAAAAQADBBcA/AGMB4y0Ag0AAAAAGgEBAQAAAAEAAwYOABcA/AEB
            GAAHjOACCQAAAAAAABoDAwgAAAAAQhIDCxAECxAGCxAHhwEQBQw8FQMNABAESQMOBFCHAjkADgRQhwM5AUkBDAQ2hAI2hQIQBg4G
            Ai+EAqQUJoQCAQ0BEAcOAUkDDgZNDgUHdACjBoQCiAI2/gEOBoUzDgcnhTMlhAKDNQwANgujBoUChTsxhgKGO4gAgz0NBDaHAib7
            AQEHjBAAAAAAAAAAAFoJIgOOAQ4ABA06AAQNLAYDBWN6AAAAAAAqBxIeCAUWAAAODQc2AAwLAAAAIi1GAAAAAAAgMYsBAAAAAToH
            b2JqLm8ucQEwiwKRAg==
            """, ["tag": "a40b", "o": ["x": 2], "value": 2, "x": 40, "optional": "none"])
    }

    @Test func asyncUsesTheSessionJobQueue() throws {
        let code = try fixture("""
            UFNCQwMAAACbaQhh4WcD3JgTeg7SJJU4CGFzeW5jLmpzAAQbcmVxdWlyZW1vZHVsZWV4cG9ydHNhbnN3ZXJuBQcGBwYBBfkC+gL7
            AvwC/QIAAAAB5gEABRoAAAAQAAAABIcEjAeMEA8AAAAA5QEBAQEBAAAACRkAMesBDASIAY5oAACMB4y+AQAgHwsDDQAAAQMPUHJv
            bWlzZS5yZXNvbHZlABoBAQEEAAABAAMGDgACFwD8AQEYAIyWAg0AAAAFAAD8AQAAAAAAAAEAAwQXAPwBjAeM3gINAAAAABoDAwUA
            AAAAFRIDhwEQBAwAFQMOBAcMUIgBMQyHAogBAQ4BSQGHAzb8ASb7AQEHjBAAAF4NiAEACAcAGhkANh4OCx8AAAACCANhZGQLDWFk
            ZCguLi4pLnRoZW4A
            """)
        let sources = Sources().withPSBC("async.js", code).entry("async.js")
        let script = Script("promises", sources, options: ScriptOptions().withUI(false))
        _ = script.poll(0.125)
        #expect(try script.query("answer") == 42)
    }

    private func fixture(_ encoded: String) throws -> [UInt8] {
        Array(try #require(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters)))
    }

    private func check(_ name: String, _ encoded: String, _ expected: ScriptData) throws {
        let ctx = try Session().context
        let bundle = try Sources().withPSBC(name, fixture(encoded)).entry(name).compile()
        #expect(ScriptData.fromVal(ctx, try ctx.evalEntry(bundle)) == expected)
    }

    @Test func currentFullModulesRetainTheirSourceAndRejectDamagedPrograms() throws {
        let code = try fixture("""
            UFNCQwMAAACbaQhh4WcD3Kjzt8UFb4WZB2luaXQudHP4BHJldHVybiAoZnVuY3Rpb24ocmVxdWlyZSwgbW9kdWxlLCBleHBvcnRz
            KSB7InVzZSBzdHJpY3QiOyA7CgoKCmZ1bmN0aW9uIGJvb20obiAgICAgICAgKSAgICAgICAgIHsKICAgIGlmIChuID4gMCkgewog
            ICAgICAgIHRocm93IG5ldyBFcnJvcigic3RyaXBwZWQtYm9vbSIpOwogICAgfQogICAgcmV0dXJuIG47Cn0KCmZ1bmN0aW9uIGRl
            c2NyaWJlKHggICAgICAgICkgICAgICAgICB7CiAgICByZXR1cm4gYHZhbHVlPSR7eH1gOwp9CgpleHBvcnRzLl9fZXNNb2R1bGUg
            PSB0cnVlOyBleHBvcnRzLmRlZmF1bHQgPSB7CiAgICBjb21wdXRlKGlucHV0ICAgICAgICkgICAgICAgICB7CiAgICAgICAgcmV0
            dXJuIGlucHV0LmJhc2UgKyAyMzsKICAgIH0sCiAgICBmblNvdXJjZSgpICAgICAgICAgewogICAgICAgIHJldHVybiBkZXNjcmli
            ZS50b1N0cmluZygpOwogICAgfSwKICAgIHN0YWNrKCkgICAgICAgICB7CiAgICAgICAgdHJ5IHsKICAgICAgICAgICAgYm9vbSgx
            KTsKICAgICAgICAgICAgcmV0dXJuICJuby1lcnJvciI7CiAgICAgICAgfSBjYXRjaCAoZSAgICAgICAgICkgewogICAgICAgICAg
            ICByZXR1cm4gU3RyaW5nKChlICAgICAgICAgKS5zdGFjayB8fCBlKTsKICAgICAgICB9CiAgICB9LAp9OwoKfSk7AGdyZXF1aXJl
            bW9kdWxlZXhwb3J0c2Jvb21kZXNjcmliZW5zdHJpcHBlZC1ib29teHZhbHVlPV9fZXNNb2R1bGVpbnB1dGJhc2Vjb21wdXRlZm5T
            b3VyY2Vuby1lcnJvcmVkZWZhdWx0EQcGBwQIAQ0BBgoFBAcICAEHDvkC+gL7AvwC/QL+AoADggODA4QDhQOGA4gDiQMAAwX/AgWB
            AwWHAwACPn8ABxoAAAAQAAAABIcGjAeMEA8AAAAA/AEBAQEAAAE/sgEACw4AfgcABxkABw0AigGSDgCMB4zUAQA2BxQTC2YNAAAB
            BQVFcnJvcgD9AQEBAQAAAbQB9QEABw0BDgBycwKMB4zMAxIAEQ0AAAAAgwIBAQEAAAGqAu8CAAWjAIICpC6MB4yyBQANAAAAAIQC
            AAAAAAAB9QKzAwEABAYWADENiACMB4yyBgAADQAAAQIRZGVzY3JpYmUudG9TdHJpbmcAEwAAAgAAAbkD7wQBAAMXkw0WAAcMAogB
            AQ0CEACVDgCMlXoVEAEZAQejAROCEw4BiAGMB4ymByQACgkAOA0AAAAAAACKAQAOACw5DQAAAgQEYm9vbRMGU3RyaW5nARDHBMYE
            GgMDBQAAAQj2BAAWEgMSBIcBFQOHAhUEDgIJJoACAQ4CSQOHAzaDAocENoQChwU2EyaGAgEHjBAAAAAAAN4DKikANiQaDaYBD5IB
            Cc0CAAAAAAA=
            """)
        let script = Script("full", Sources().withPSBC("init.ts", code), options: ScriptOptions().withUI(false))
        #expect(try script.query("compute", [["base": 19]]) == 42)
        #expect(try script.query("fnSource").asStr?.contains("value=") == true)

        // A recomputed checksum must not make invalid instruction data acceptable.
        for malformed in [Array(code.dropLast()), code + [0], Array(code.prefix(100))] {
            let invalid = checked(malformed)
            #expect(throws: ScriptError.self) { try Sources().withPSBC("init.ts", invalid).compile() }
            let fallback = Sources().with("init.ts", "return 42").withPSBC("init.ts", invalid)
            #if RunePsychoScriptRuntimeOnly
            #expect(throws: ScriptError.self) { try fallback.compile() }
            #else
            let valid = try fallback.compile()
            let ctx = try Session().context
            #expect(ScriptData.fromVal(ctx, try ctx.evalEntry(valid)) == 42)
            #endif
        }
    }

    private func checked(_ bytes: [UInt8]) -> [UInt8] {
        var output = bytes
        let checksum = PSBC.checksum(bytes[24...])
        for i in 0..<8 { output[16 + i] = UInt8(truncatingIfNeeded: checksum >> (i * 8)) }
        return output
    }

    @Test func currentStrippedPayloadValidatesEvenWhenTheChecksumMatches() throws {
        // module.exports = 42
        let code = try fixture("""
            UFNCQwMAAACbaQhh4WcD3OrdZ4n1qa3dB2luaXQuanMABBRyZXF1aXJlbW9kdWxlZXhwb3J0cwMHBgcD+QL6AvsCAAAAAAACGgAA
            ABAAAAAEhwGMB4wQDwAAAAAaAwMDAAAAAAYOAQxUJvsBAQeMWCIhAAAAAAA=
            """)
        for end in 24..<code.count {
            let broken = checked(Array(code.prefix(end)))
            #expect(throws: ScriptError.self) { try PSBC.decode(broken, at: "init.js") }
        }
        for (offset, byte): (Int, UInt8) in [(33, 0x80), (56, 127), (78, 255), (79, 99), (101, 4), (105, 255)] {
            var invalid = code
            invalid[offset] = byte
            let bytes = checked(invalid)
            #expect(throws: ScriptError.self) { try PSBC.decode(bytes, at: "init.js") }
        }
    }
}
