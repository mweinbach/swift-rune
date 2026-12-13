# Running a WebAssembly guest in a browser worker

[`WasmWorker`](../Sources/Rune/WasmWorker.swift) runs a small WebAssembly module in a dedicated browser worker. The Swift app remains on the browser thread. Each worker runs one request at a time and keeps its guest instance alive between successful calls.

## Package a guest

The guest must have no imports. It provides four [exports](../Sources/Rune/WasmWorkerConfig.swift) by default.

| Export | Contract |
| --- | --- |
| `memory` | Linear memory shared by the guest’s three functions |
| `alloc_input(n: i32) -> i32` | Return a nonzero address where the host can write `n` bytes. The host skips this call for an empty request. |
| `run(n: i32) -> i32` | Read the input and return the output length in bytes. A zero length means success with an empty result. |
| `out_ptr() -> i32` | Return the nonzero address of a nonempty result. The host copies it before starting the next job. |

For example, save this as `uppercase.c`. It uppercases ASCII letters in place, preserving all other UTF-8 bytes.

```c
static unsigned char buffer[4096];

unsigned alloc_input(unsigned count) {
    return count <= sizeof buffer ? (unsigned)buffer : 0;
}

unsigned run(unsigned count) {
    for (unsigned i = 0; i < count; ++i) {
        if (buffer[i] >= 'a' && buffer[i] <= 'z') {
            buffer[i] -= 'a' - 'A';
        }
    }
    return count;
}

unsigned out_ptr(void) {
    return (unsigned)buffer;
}
```

With Clang’s WebAssembly target and `wasm-ld` installed, build the guest separately from the Swift app.

```sh
clang --target=wasm32-unknown-unknown -Oz -nostdlib uppercase.c \
    -Wl,--no-entry -Wl,--export-memory -Wl,--export=alloc_input \
    -Wl,--export=run -Wl,--export=out_ptr -o uppercase.wasm
```

Serve `uppercase.wasm` next to the page that starts the app, or use an absolute URL for that asset. [`scripts/build-web.sh`](../scripts/build-web.sh) includes the host bridge when building the app. Deploy your guest alongside those generated assets. A restrictive content security policy must allow the guest fetch, WebAssembly compilation and the [worker’s Blob URL](../Sources/Rune/Resources/Web/rune-web-wasm-worker.mjs).

## Send requests from Swift

Keep the worker in long-lived app state. Creating one inside the view would restart it on every rebuild. The URL initializer defers fetching until the first request. Use `WasmWorker(bytes:config:)` if the app already has the module bytes.

```swift
import Rune

#if os(WASI)
final class Uppercase {
    private let worker: WasmWorker

    init() throws(WasmWorkerError) {
        let config = WasmWorkerConfig(maxInputBytes: 4096, maxOutputBytes: 4096)
        worker = try WasmWorker(url: "./uppercase.wasm", config: config)
    }

    func convert(
        _ text: String,
        done: @escaping (Result<String, WasmWorkerError>) -> Void
    ) throws(WasmWorkerError) {
        try worker.request(Array(text.utf8)) { result in
            done(result.map { String(decoding: $0, as: UTF8.self) })
        }
    }

    func stop() { worker.terminate() }
}
#endif
```

Calling `convert(_:done:)` with `"Rune café"` returns `.success("RUNE CAFé")` through the callback. Handle a thrown error at the call site. For example, a string over 4096 **bytes** exceeds this guest’s buffer and never enters the queue. After admission the callback receives exactly one result. Use `setWaker(_:)` to wake a sleeping view after the callback updates state.

## Limits and lifecycle

The [configuration](../Sources/Rune/WasmWorkerConfig.swift) defaults to a 4 MiB module, 64 KiB input, 1 MiB output and 64 queued jobs in addition to the running job. `pendingCount` includes the running job. The default fetch timeout is 30 seconds, initialization deadline is 5 seconds and request deadline is 250 milliseconds. A job’s request timer starts when the host sends it to the worker.

A failed module fetch leaves the worker in `.failed`. Create a new worker to retry that URL. A guest trap, timeout or crash fails the active job and allows queued work to restart after backoff. `terminate()` cancels outstanding jobs with `.disposed` and rejects future requests. Terminating a worker while it is busy can invoke callbacks synchronously.

For different export names, pass `WasmWorkerExports` in the configuration. The host manages [message framing](../Sources/Rune/WasmWorkerWire.swift) and validates memory ranges. The guest receives only your payload bytes.

## Verify the integration

- [Swift tests](../Tests/RuneTests/WasmWorkerTests.swift) cover admission, deadlines, cancellation and stale replies.
- Run `node --test Tests/Browser/wasm-worker.test.mjs` for the [JavaScript transport tests](../Tests/Browser/wasm-worker.test.mjs).
- The [worker probe](../Tests/Browser/WorkerApp/Sources/WorkerProbe/main.swift) and [browser fixture](../Tests/Browser/worker-wasi.html) exercise both constructors, failure recovery and disposal in a mounted Swift reactor. Use the [browser test runner](../Tests/Browser/run.mjs) with `--fixture worker-wasi --worker-wasm path/to/WorkerProbe.wasm` and the same WASI shim as the other browser fixtures.
