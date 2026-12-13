// The guest has no imports. It can only return a bounded, untrusted display
// list for validation by the reactor's MathWire decoder.
export function installRuneMathWorker(port) {
    let guest = null;
    port.onmessage = async ({data}) => {
        if (data?.kind === 'init') {
            try {
                const { instance } = await WebAssembly.instantiate(data.wasm, {});
                guest = instance.exports;
                port.postMessage({ kind: 'ready' });
            } catch {
                guest = null;
                port.postMessage({ kind: 'initFailed' });
            }
            return;
        }
        if (data?.kind !== 'eval') return;

        const { id, tex } = data;
        const reply = bytes => port.postMessage({kind: 'answer', id, bytes}, bytes ? [bytes] : []);
        if (!guest || !(tex instanceof ArrayBuffer) || !tex.byteLength || tex.byteLength > 16 * 1024) {
            reply(null);
            return;
        }
        try {
            const ptr = guest.alloc_input(tex.byteLength) >>> 0;
            if (!ptr) return reply(null);
            new Uint8Array(guest.memory.buffer, ptr, tex.byteLength).set(new Uint8Array(tex));
            const length = guest.render_tex(tex.byteLength) >>> 0;
            if (!length || length > 1024 * 1024) return reply(null);
            const start = guest.out_ptr() >>> 0;
            reply(new Uint8Array(guest.memory.buffer, start, length).slice().buffer);
        } catch {
            // A trapping guest may have corrupted its own state. Ask the
            // reactor to fence this attempt and create a fresh worker.
            guest = null;
            port.postMessage({ kind: 'crashed' });
        }
    };
}

if (typeof WorkerGlobalScope !== 'undefined' && self instanceof WorkerGlobalScope) {
    installRuneMathWorker(self);
}
