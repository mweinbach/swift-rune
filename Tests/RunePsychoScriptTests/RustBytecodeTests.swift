import Foundation
import Testing
@testable import RunePsychoScript

@Suite("Rust Rune PSBC v3")
struct RustBytecodeTests {
    // Generated with scripts/precompile-psychoscript.py from Rust eb55b61a.
    // Each module is supplied as bytes only, so a source fallback cannot pass the test.
    @Test func rustProducedModulesExecuteInSwift() throws {
        // init.js  module.exports = {ok:true};
        let plain = try #require(Data(base64Encoded: """
            UFNCQwMAAABCOpLFx7j8NTTowOy9fcezB2luaXQuanNLcmV0dXJuIChmdW5jdGlvbihyZXF1aXJlLCBtb2R1bGUsIGV4cG9y
            dHMpIHttb2R1bGUuZXhwb3J0cyA9IHtvazp0cnVlfTsKfSk7ABZyZXF1aXJlbW9kdWxlZXhwb3J0c29rBAcGBwIE+QL6AvsC
            /AIAAAAAAAIaAAAAEAAAAASHAYwHjBAPAAAAABoDAwMAAAEISQAIDgFJAQk2/AEm+wEBB4xYIggFIwAAAAAA
            """, options: .ignoreUnknownCharacters))
        // init.ts  import {add} from "./lib/add"; return { value: add(17,25) };
        let entry = try #require(Data(base64Encoded: """
            UFNCQwMAAABCOpLFx7j8NeGOmUaddlMTB2luaXQudHOOAXJldHVybiAoZnVuY3Rpb24ocmVxdWlyZSwgbW9kdWxlLCBleHBv
            cnRzKSB7InVzZSBzdHJpY3QiOyBjb25zdCBfX20wID0gcmVxdWlyZSgiLi9saWIvYWRkIiksIGFkZCA9IF9fbTAuYWRkOyBy
            ZXR1cm4geyB2YWx1ZTogYWRkKDE3LDI1KSB9Owp9KTsAIXJlcXVpcmVtb2R1bGVleHBvcnRzX19tMC4vbGliL2FkZAUHBgcE
            CQT5AvoC+wL8AgABBf0CAAAAAhoAAAAQAAAABIcBjAeMEA8AAAAAGgMDBQAAAQiMAQAVCxADCxAEDgAHDQCIARADowPlARAE
            SQEOBAcMIgwyiAI2C4wHjBAAAAB+ABAPDUYLLhIACAYNDREAAAIHB3JlcXVpcmUQA2FkZAA=
            """, options: .ignoreUnknownCharacters))
        // lib/add.ts  export function add(a:number, b:number):number { return a + b; }
        let math = try #require(Data(base64Encoded: """
            UFNCQwMAAABCOpLFx7j8NQWPxMIa607hCmxpYi9hZGQudHOsAXJldHVybiAoZnVuY3Rpb24ocmVxdWlyZSwgbW9kdWxlLCBl
            eHBvcnRzKSB7InVzZSBzdHJpY3QiOyAgICAgICAgZnVuY3Rpb24gYWRkKGEgICAgICAgLCBiICAgICAgICkgICAgICAgIHsg
            cmV0dXJuIGEgKyBiOyB9IGV4cG9ydHMuX19lc01vZHVsZSA9IHRydWU7IGV4cG9ydHMuYWRkID0gYWRkOwp9KTsAIHJlcXVp
            cmVtb2R1bGVleHBvcnRzYWJfX2VzTW9kdWxlBgcGBwEBCgb5AvoC+wL8Av0C/gIAAAAAAAMaAAAAEAAAAASHAowHjBAPAAAA
            AOUBAgICAAABQXoABGYAAAGMB4zkAQ0AAAAAGgMDBAAAAQiqAQALhwEQAw4CCSb+AQEPAgMm5QEBB4wQAOYBKikANgAAAAAA
            AA==
            """, options: .ignoreUnknownCharacters))

        let ctx = try Session().context
        let js = try Sources().withPSBC("init.js", Array(plain)).compile()
        #expect(ScriptData.fromVal(ctx, try ctx.evalEntry(js)) == ["ok": true])
        let ts = try Sources().withPSBC("init.ts", Array(entry)).withPSBC("lib/add.ts", Array(math)).compileLazy()
        #expect(ts.compiledModuleCount == 1)
        #expect(ScriptData.fromVal(ctx, try ctx.evalEntry(ts)) == ["value": 42])
        #expect(ts.compiledModuleCount == 2)
        #expect(ts.cachedModuleCount == 0)
    }
}
