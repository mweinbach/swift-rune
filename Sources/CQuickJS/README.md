# Rune script runtime dependencies

The C target is private to RunePsychoScript. It builds the QuickJS-NG interpreter, without the libc module, shell, filesystem or dynamic module loader. Application bindings, UI, module lookup and scheduling are implemented in Swift. The scripts and precompiled boot image are embedded with Clang so browser reactors need no WASI preopened directory.

* `vendor/` contains the core interpreter and headers from [quickjs-ng/quickjs v0.18.0](https://github.com/quickjs-ng/quickjs/tree/d7215b0ad3fc2c562e8317fd9bca058fd4863804), under the [MIT license](vendor/LICENSE). Only dtoa, libregexp, libunicode and quickjs are built.
* `Scripts/babel-parser.js` is the unmodified CommonJS distribution file `lib/index.js` from [@babel/parser 7.29.2](https://www.npmjs.com/package/@babel/parser/v/7.29.2), under the [MIT license](Scripts/BABEL-LICENSE). Its SHA-256 is `ed7898f47b44af2eea53787c6e71182d9414594961f7aff60e333f4c5c6a3226`. It runs in a separate compiler context, never in the application VM.
* `Scripts/prelude.js` is the [Rune prelude](https://github.com/anomalyco/rune/blob/b6db6aed5a00ec9dd75e065baaad68731487102e/crates/rune-psychoscript/src/prelude.js) under Rune's MIT license. Keep this in sync with the host callbacks.

## Precompiled modules

Use `Sources.withPSBC("init.ts", bytes)` for packages. The key is the normalized path inside the script folder, including the original script extension. Current Rust PSBC v3 works with and without source. Older Rune caches and Swift's local source cache still load. The full build falls back to accompanying nonempty source if a cache is stale, corrupt or named for another file.

Both `precompileModule` and `precompileModuleStripped` emit PSBC v3 for Rust and Swift. The full form retains transformed source and function text. The stripped form keeps module names, function names and literal data. Locations in stripped code resolve to line 1, column 1. Source stripping is unsuitable for hiding secrets.

```swift
let bytes = try precompileModuleStripped("init.ts", "const answer: number = 42; return answer")
let bundle = try Sources().withPSBC("init.ts", bytes).compile()
let result = try Session().context.evalEntry(bundle)
```

The compiler runs `Scripts/transform.js` and `Scripts/psbc.js` in the isolated Babel context. It parses the wrapped module without running application code. Its instruction schema and built-in atom tables come from the Swift decoder. The entry point validates the result before returning it.

Build with the SwiftPM trait `RunePsychoScriptRuntimeOnly` to omit Babel, the source transformer, the bytecode compiler and live file watching. This profile accepts precompiled modules only. It rejects raw modules and invalid caches even if a fallback is present. The bundled panel and its checks use stripped artifacts in this profile. Swift still uses QuickJS internally to compile the checked instruction wrapper and its host bindings.

To reproduce artifacts from the upstream compiler, use a matching trusted Rust checkout. Here `assets/init.ts.psbc` is the output for `scripts/init.ts`.

```sh
python3 scripts/precompile-psychoscript.py --upstream "$UPSTREAM_DIR" \
  --root scripts --out assets --strip init.ts
```

Only the upstream reference compiler needs the Rust toolchain. For the sample assets, each top-level folder is its own virtual filesystem. Run the following from the Swift package root, removing `--check` to regenerate.

```sh
d=Sources/Examples/CPanelScripts/scripts
python3 scripts/precompile-psychoscript.py --upstream "$UPSTREAM_DIR" \
  --root "$d" --out "$d" --packages --strip --check \
  $(cd "$d" && find . -name '*.js' | sort)
python3 scripts/build-psychoscript-prelude.py --check
```

The prelude image is trusted executable code generated from the reviewed `Scripts/prelude.js` using the exact vendored QuickJS revision. Regenerate it on changes to either input. Only the statically linked prelude and bytecode compiled locally by QuickJS may reach `JS_ReadObject`. Serialized script packages are parsed separately by Swift. The PSBC checksum detects accidental corruption and provides no authentication.
