const mathAssetCap = 2 * 1024 * 1024;

async function readMathAsset(response) {
    const mime = response.headers.get('Content-Type')?.split(';')[0].trim().toLowerCase();
    const declared = Number(response.headers.get('Content-Length'));
    if (!response.ok || mime === 'text/html' || mime === 'application/xhtml+xml' || declared > mathAssetCap) {
        response.body?.cancel().catch(() => {});
        return null;
    }
    if (!response.body?.getReader) {
        const bytes = await response.arrayBuffer();
        return bytes.byteLength <= mathAssetCap ? bytes : null;
    }
    const reader = response.body.getReader();
    // Content-Length can be missing or smaller than the decompressed body.
    // Keep just one growing buffer, even for streams split into tiny chunks.
    let bytes = new Uint8Array(Number.isSafeInteger(declared) && declared > 0 ? declared : 0);
    let length = 0, finished = false;
    try {
        for (;;) {
            const {done, value} = await reader.read();
            if (done) {
                finished = true;
                return length === bytes.length ? bytes.buffer : bytes.buffer.slice(0, length);
            }
            if (!(value instanceof Uint8Array) || value.byteLength > mathAssetCap - length) return null;
            const end = length + value.byteLength;
            if (end > bytes.length) {
                const expanded = new Uint8Array(Math.min(mathAssetCap, Math.max(end, 4096, 2 * bytes.length)));
                expanded.set(bytes);
                bytes = expanded;
            }
            bytes.set(value, length);
            length = end;
        }
    } finally {
        if (!finished) reader.cancel().catch(() => {});
        reader.releaseLock();
    }
}

// The Swift machine owns deadlines, backoff and queue admission. This
// adapter starts at most one worker per reactor, including all its islands.
export function createRuneMathLoader(wasm, makeWorker = () => new Worker(
    new URL('./rune-web-math-worker.mjs', import.meta.url), { type: 'module', name: 'rune-math' }
), fetchAsset = (...args) => fetch(...args)) {
    const timers = new Map(), fetches = new Map();
    const wasmAsset = 8, fontAsset = 9;
    let live, disposed = false, draining = false;
    const ready = 1, spawnFailed = 2, initFailed = 3, crashed = 4, postFailed = 5, answer = 6, due = 7;

    function notify(code, token, bytes) {
        if (disposed) return;
        const asset = code === wasmAsset || code === fontAsset;
        if (!asset && timers.has(token)) {
            clearTimeout(timers.get(token));
            timers.delete(token);
        }
        let length = 0;
        const limit = asset ? mathAssetCap : code === answer ? 1024 * 1024 : 0;
        if (bytes instanceof ArrayBuffer && bytes.byteLength > 0 && bytes.byteLength <= limit) {
            const address = wasm.rune_web_buffer(bytes.byteLength) >>> 0;
            if (address) {
                new Uint8Array(wasm.memory.buffer, address, bytes.byteLength).set(new Uint8Array(bytes));
                length = bytes.byteLength;
            }
        }
        wasm.rune_web_math_event(code, token, length);
        drain();
    }

    function kill(id) {
        if (!live || live.id !== id) return;
        const { worker } = live;
        live = null;
        worker.onmessage = worker.onerror = worker.onmessageerror = null;
        worker.terminate();
    }

    function spawn(id, module) {
        if (live) kill(live.id);
        try {
            const worker = makeWorker();
            live = { worker, id };
            worker.onmessage = ({data}) => {
                if (live?.worker !== worker) return;
                switch (data?.kind) {
                case 'ready': notify(ready, id); break;
                case 'initFailed': notify(initFailed, id); break;
                case 'crashed': notify(crashed, id); break;
                case 'answer':
                    if (typeof data.id === 'bigint') notify(answer, data.id, data.bytes);
                    break;
                }
            };
            worker.onerror = worker.onmessageerror = event => {
                event.preventDefault?.();
                if (live?.worker === worker) notify(crashed, id);
            };
            worker.postMessage({kind: 'init', wasm: module}, [module]);
        } catch {
            kill(id);
            notify(spawnFailed, id);
        }
    }

    function cancel(slot) {
        fetches.delete(slot.kind);
        clearTimeout(slot.timer);
        slot.controller?.abort();
    }

    function startFetch(kind, attempt, delay, urlBytes) {
        if (fetches.has(kind)) cancel(fetches.get(kind));
        const slot = {kind};
        fetches.set(kind, slot);
        const done = bytes => {
            if (fetches.get(kind) !== slot) return;
            if (!bytes) cancel(slot);
            else {
                fetches.delete(kind);
                clearTimeout(slot.timer);
            }
            notify(kind === 1n ? wasmAsset : fontAsset, attempt, bytes);
        };
        slot.timer = setTimeout(() => done(null), delay);
        try {
            slot.controller = new AbortController();
            const url = new TextDecoder().decode(urlBytes);
            Promise.resolve(fetchAsset(url, {signal: slot.controller.signal}))
                .then(response => fetches.get(kind) === slot ? readMathAsset(response) : null)
                .then(done, () => done(null));
        } catch {
            done(null);
        }
    }

    function reset() {
        for (const slot of fetches.values()) cancel(slot);
        if (live) kill(live.id);
        for (const timer of timers.values()) clearTimeout(timer);
        timers.clear();
    }

    function drain() {
        if (disposed || draining) return;
        draining = true;
        try {
            let size;
            while ((size = wasm.rune_web_math_next()) >= 24) {
                // Read the whole command before calling back into Swift. Any
                // subsequent allocation can replace memory.buffer.
                const start = wasm.rune_web_buffer(0) >>> 0;
                const view = new DataView(wasm.memory.buffer, start, size);
                const kind = view.getUint32(0, true);
                const worker = view.getBigUint64(4, true);
                const attempt = view.getBigUint64(12, true);
                const delay = view.getUint32(20, true);
                const payload = () => new Uint8Array(view.buffer, start + 24, size - 24).slice().buffer;
                switch (kind) {
                case 1:
                    spawn(worker, payload());
                    break;
                case 2:
                    kill(worker);
                    break;
                case 3:
                    if (!live || live.id !== worker) {
                        notify(postFailed, attempt);
                        break;
                    }
                    try {
                        const tex = payload();
                        live.worker.postMessage({kind: 'eval', id: attempt, tex}, [tex]);
                    } catch {
                        notify(postFailed, attempt);
                    }
                    break;
                case 4:
                    if (timers.has(attempt)) clearTimeout(timers.get(attempt));
                    timers.set(attempt, setTimeout(() => notify(due, attempt), delay));
                    break;
                case 5:
                    startFetch(worker, attempt, delay, payload());
                    break;
                case 6:
                    reset();
                    break;
                }
            }
        } finally {
            draining = false;
        }
    }

    return {
        drain,
        dispose() {
            if (disposed) return;
            disposed = true;
            reset();
            wasm.rune_web_math_dispose?.();
        }
    };
}
