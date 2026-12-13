# Updating an existing Swift Rune app

This guide covers the changes from [Rust #3354](https://github.com/anomalyco/rune/commit/dc55e616eab6fbc9512af17c9af13e5d7292e9fd) through [#6651](https://github.com/anomalyco/rune/commit/b6db6aed5a00ec9dd75e065baaad68731487102e).

## Keep existing imports

Existing apps can keep importing `Rune` and `RuneKit`. The new [library products](products-and-modules.md) expose the same Swift types. `RuneLuau`, `rune-luau-panel` and `rune-luau-bench` remain available alongside `RunePsychoScript`. The JavaScript panel uses QuickJS. The existing Luau panel still uses the Swift VM.

All widgets remain available unless you select `RuneKitCoreOnly`. Disabling the default `DesktopMedia` trait still leaves the normal widget set in place.

## Check window titles and insets

`App` and `SharedWindowSpec` now use `Chrome.default`, like secondary windows. On macOS, content extends under the titlebar. When laying out a sidebar or toolbar, reserve space for the controls using `cx.titlebarInset()`. An app that relies on the previous native, titled window can keep it with `.chrome(.standard)`. This also keeps the headless inset at zero.

## Review code that switches over input events

These cases carry extra data. Most constructors have defaults for the new arguments. When destructuring a case in a `switch`, bind each new value or use `_`. If you only need the case name, a pattern like `case .touch:` still works.

| Case | Change to the associated values |
| :--- | :--- |
| `PhysicalInput.key` | Adds `text` and `consumedMods` at the end. |
| `AndroidMachineEvent.touch`, `IOSHostEvent.touch` | Adds `telemetry` at the end. |
| `AndroidMachineEffect.touch`, `IOSHostEffect.touch` | Adds `kind` and `metrics` at the end. |
| `AndroidMachineEvent.frameDone` | Adds `drew` as the first value. |
| `ScrollMode.Event.coast` | Adds `source` after `moving`. |
| `ScrollMode.Effect.tell` | Carries `byHand` and `source`. The original `.tell` value represents a manual update with no specified source. |
| `WebA11yScheduleState.idlePending` | Adds `since` after `attempt` and `forced`. |
| `WaylandShortcutSession.State.bound` | Adds `active` after `committed`. |

For example, a keyboard handler that ignores the new text and modifier metadata can match the first four fields like this.

```swift
if case let .key(key, mods, pressed, isRepeat, _, _) = input {
    handlePhysicalKey(key, mods, pressed, isRepeat)
}
```

Check exhaustive switches for new cases, particularly in custom window hosts. Applications that forward keyboard events can keep the `[KeyEvent]` overload of `keyDownWithClipboardSync`. Hosts that need raw key data can send `RawKeyEvent` and `KeyCommands` through the new overload.

## Review host callbacks and stored values

- `OverlayHandle.update` can queue work until the overlay is ready. Mark forwarded closures `@escaping`. Capture the values you need before returning from a function with `inout` parameters.
- `Tracked.id` now uses a `UInt64` logical identifier. Widen explicitly typed `UInt32` variables that receive new IDs. `trackedAllHold` still accepts previously recorded `UInt32` IDs. Encoding a tracked value records a read and writes the underlying value. Decoding creates a fresh ID.
- `PaintShiftFlags.rawValue` is now `UInt16`. The initializer accepts the previous `UInt8` masks. Keep all 16 bits when storing new masks.
- `PixelHold` stores its drawn position as a `Double` for long scrolling ranges. Existing `Float` initializers and `y` are available. Use `y64` to keep the full precision.
- `PlatformTextScale`, `HourCycle` and `IOSPicker.FilterPattern` remain available as aliases.

## Match an effect to a draw

Use `EffectSite.instanceIndex` to look up the matching `EffectSlot.index` when porting a Rust `EffectSite::index` callback. The existing Swift `EffectSite.index` counts only effects. For example, if a frame draws two rectangles before its first effect, that effect has `instanceIndex == 2` and `index == 0`.

## Read image and text snapshots

`PaintImage.rgba8` now holds the full straight-alpha image at `sizePx`. To replay it, sample the normalized source edges `[left, top, right, bottom]` in `crop` and draw the result into `rect`. Multiplying the horizontal edges by the source width and the vertical edges by the source height gives pixel coordinates.

Swift keeps fractional crop origins when drawing `Pixels`. Use `.surfaceSnapCropOrigin()` to round the origin to a texel after mip selection, as in the Rust renderer and the matched example. The span can still be fractional.

`PaintTextRun.bytes` indexes the UTF-8 bytes of `display`. A ligature uses the color at its first logical byte even if a style boundary falls between its letters. Its editing cells remain available in `clusters`. A clipped label can omit whole runs, so use the reported ranges when extracting visible text.

On desktop, automatic optical sizing follows the logical font size of each span. A 13 pt label at 2× still selects `opsz` 13 before the font’s axis limits apply. A value in `variations` overrides automatic sizing. Use `.opticalSizing(.fixed(17))` to override both, or `.opticalSizing(.fontDefault)` to leave the axis unchanged.

Pill labels and span boxes reserve whole device pixels on each side. A chip follows the font metrics of its label even when an adjacent image makes the line taller. To measure the result after layout, read the element’s `textSize`. The reported size includes the inline spacers.

## Update the browser host and the Wasm module together

`scripts/build-web.sh --out` stages a standalone `index.html` with the app. Use `--no-html` for an existing host, or delete the generated marker comment from the page to keep your edits. The built-in WASI host supports console output and has no mounted files. Apps using a filesystem can supply their own WASI host. For live reload, run the script with `--watch` and serve the output directory, including `.stamp`.

Deploy the `Web/` resources alongside the matching Wasm build. The host negotiates loop updates per canvas. A moving element can reuse the prior scene while changing its position, color or opacity. Resizing, restoring a GPU device or replacing an atlas forces the next complete upload. WebAssembly still redraws horizontal marquees and counter-sliding pairs in full, as Rust does.

Lab, Cursed Settings and Showreel use WebGPU for their effect passes. Deploy the `Web` directory produced by `scripts/build-web.sh` with the matching Wasm file. The host loads the extra shaders only for a demo with the `rune_demo_frame` export. WebGL2 and CPU fallback keep the ordinary UI. Open a registered scene with `?scene=fire` or `?scene=lamp`. To exercise a demo in Chromium, pass `--webgpu --demo-wasm path/to/rune-lab.wasm --wasi-shim path/to/dist` to `Tests/Browser/run.mjs`. The default scene is `fire`. Use `--demo-scene lamp` with Lab to check lighting.

If the canvas refuses configuration, Rune retries after 50, 100, 200 and 400 ms. After a fifth refusal it waits for a resize. During that wait the app can still receive updates and run timers.

The browser sends a cancelable `runegpufallback` event on the canvas when GPU startup or recovery fails. Its `detail` contains `stage` and `reason`. If your page supplies its own failure UI, call `event.preventDefault()` to suppress the built-in message. Swift apps can observe the same failure with `onGpuFallback`.

The app’s `ambientFps` and `unfocusedFps` settings now reach browser windows created from an `AppSpec`. Use `onRest` for cleanup after a visible idle interval. During continuous drawing, `onActiveTrim` runs after the runtime trims unused caches. Keep both callbacks short. Return `true` if the callback changes visible state.

Touch selection handles and the text menu follow the focused field, including fields in a child window. Custom overlays should leave the canvas and its handles available for pointer capture. Browser spelling can run off the main thread when the page allows blob workers. See the [browser setup instructions](../README.md) for font loading and dictionary options.

Web Hello accepts the upstream browser URLs as well as its existing `--proof` arguments. For example, `?input-proof&audit&zoom=1.5` opens the input audit, and `?image-scaled-proof` loads the scaled raster and SVG fixtures. Only test with sample data. These pages expose their results to scripts in the same document. The password fields report scalar counts only.

## Save the last desktop appearance

On Linux, call `lastAppearance(saved, keep: save)` before opening the first window. Pass `nil` on first launch. Rune uses the saved colors and motion setting while it waits for the XDG Settings portal. It sends changed `Appearance` values to your `@Sendable` save function on a serial background queue. `Appearance` conforms to `Codable`. Apps that call `leavePreferencesToApp()` continue to manage these settings themselves. Other platforms ignore the hook.

## Read headless dumps

Headless `--tree` output uses upstream paths, eight-digit RGBA colors and a window accessibility root. Existing apps can keep using `Runtime.enrichedTreeJSON()` for Swift paths and the native color format. The tree, inspector, motion checks and semantic captures use the reported role name. For example, `.role(.image)` reports `image` and the inspector also accepts the Swift spelling `img`. A custom role is searchable by its own name. See [snapshots and layout trees](testing-and-deployment.md#snapshots--layout-trees) for path examples.

Use a complete path from the dump to disambiguate repeated keys. A `TextField` named `name` accepts `tx.focus("name/wrapper/input")` and the native `tx.focus("name-input")`. The suffix `input` is also useful when there is only one visible editor. If an authored key contains a slash, `childPath("form", "row/0")` produces `form/#!row%2F0`. A selector for the sibling named `0` will not match part of `row/0`.

In portable dumps, `selected` contains the selected text as it would be copied, and a focused editor’s `caret` describes the insertion line. Use the Swift inspector for control selection state and the painted caret’s actual insets. Secure fields omit their text, selection and caret from the trace.

The overlay demos keep their Swift previews. For the Rust overlay lab’s compact strip and picker, use `rune-overlay-lab --compact` or select `--window lab`. For the 1 pt glass-panel host, select `--window panel`. A plain headless capture of `rune-glass-panel` shows the full composition. Its `asking`, `flight`, `docked` and `mark` scenes are also available with the named window.

## Use the knobs sidebar

The sidebar includes presets for the current group and a picker for returning to the page. Arrow keys reveal the active row in the scroll area. With focus in the sidebar, Tab and Shift-Tab cycle through visible page and group headings, including while filtering. Swift retains the `knobs-side-shell` and `knobs-side-panel` keys, its custom filter binding and the optional disk controls. A single row now accepts both the named Swift selector (`knob-Card radius`) and the indexed trace selector (`knobs-knob-0`). Include the group for a specific row, such as `knobs-sec-1/body/knobs-card/knobs-knob-0`. Headless dumps use the indexed path and layout order. The Swift inspector keeps the original names and paint order.

## Check an upstream update

The [upstream map](../.agents/skills/upstream-rune-sync/references/upstream-map.json) pairs Rust sources with implementation and test files. The audit checks path coverage. Test behavior separately on each platform you ship.

```sh
swift run rune-parity status --upstream /path/to/rune
swift run rune-parity diff-commits --upstream /path/to/rune
swift run rune-parity compare-renders --upstream /path/to/rune --example hello --scene on --out-diff /tmp/hello-diff.png
```

To check the math resources, run `scripts/build-math-wasm.sh --source /path/to/rune --check` with Rust 1.99.1, its `wasm32-unknown-unknown` target and Node.js. The script rebuilds the guest, checks the source digest and font pack, and compares the guest’s display lists with the published module. Rust embeds host-specific path separators, so the script checks the shipped bytes against the pinned upstream archive. Omit `--check` to refresh the resources from that archive.

To compare disabled controls on a GPU, use a fresh directory outside the checkout. On the first pass, `RUNE_KIT_RECORD_BASELINE` writes both the legacy per-item fade and the current grouped opacity. Unset the flag for byte comparisons on subsequent runs. The optional timing test measures 60 draws per mode after eight warm-ups.

```sh
export RUNE_KIT_PIXEL_BASELINE="$(mktemp -d)"
RUNE_KIT_RECORD_BASELINE=1 swift test --filter GalleryLayerTimingTests
RUNE_KIT_GPU_TIMING=1 swift test --filter GalleryLayerTimingTests
```

The Swift desktop hosts keep their native rendering backends. For example, Windows uses OpenGL over WGL, so the map describes the equivalent shader path for upstream Direct3D assets. See the [platform support matrix](products-and-modules.md#platform-support-matrix) and the [testing guide](testing-and-deployment.md) for build requirements.
