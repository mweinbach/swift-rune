import { fetchBytesStrict } from './rune-web-fetch.mjs';

// Request identifiers are local to a single WebAssembly instance. Each host
// owns its AbortControllers, including when two reactors request the same URL.
export function createRuneLottieLoader(wasm) {
    const pending = new Map();
    const decoder = new TextDecoder();
    const encoder = new TextEncoder();
    let disposed = false;

    function cancel(id) {
        const controller = pending.get(id);
        pending.delete(id);
        controller?.abort();
    }

    function start(id, url, limit) {
        cancel(id);
        const controller = new AbortController();
        pending.set(id, controller);
        function finish(status, data) {
            if (disposed || pending.get(id) !== controller) return;
            pending.delete(id);
            const address = wasm.rune_web_buffer(data.byteLength) >>> 0;
            if (!address) {
                wasm.rune_web_lottie_finish(id, 1, -1);
                return;
            }
            new Uint8Array(wasm.memory.buffer, address, data.byteLength).set(data);
            wasm.rune_web_lottie_finish(id, status, data.byteLength);
        }
        fetchBytesStrict(url, limit, undefined, 0, controller.signal).then(
            ([,, bytes]) => finish(0, bytes),
            error => finish(error?.runeRedirect ? 2 : 1, encoder.encode(String(error?.message || error).slice(0, 256))),
        );
    }

    return {
        drain() {
            if (disposed) return;
            let size;
            while ((size = wasm.rune_web_lottie_next()) >= 12) {
                const address = wasm.rune_web_buffer(0) >>> 0;
                const [id, limit, cancelled] = new Uint32Array(wasm.memory.buffer, address, 3);
                if (cancelled) cancel(id);
                else start(id, decoder.decode(new Uint8Array(wasm.memory.buffer, address + 12, size - 12)), limit);
            }
        },
        dispose() {
            disposed = true;
            for (const id of pending.keys()) cancel(id);
        },
    };
}
