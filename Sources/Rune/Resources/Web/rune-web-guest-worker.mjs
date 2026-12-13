// Each loaded guest owns an isolated worker. The compiled module can also
// serve synchronous calls when the browser disallows Blob workers.
import { decodeWireFrame, WIRE_KIND_REQUEST, WIRE_KIND_REPLY_OK, WIRE_KIND_REPLY_ERR } from './rune-web-wasm-worker.mjs';

export function createGuestWorker(module, {script, maxInput, maxOutput, deadline, ready, reply}) {
    const pending = new Map();
    let worker, url, starting, initialized = false, suspended = false, disposed = false;

    function revoke() {
        if (!url) return;
        try { URL.revokeObjectURL(url); } catch {}
        url = null;
    }

    function stop() {
        clearTimeout(starting);
        if (worker) {
            worker.onmessage = worker.onmessageerror = worker.onerror = null;
            worker.terminate();
            worker = null;
        }
        revoke();
        const interrupted = pending.size > 0;
        for (const timer of pending.values()) clearTimeout(timer);
        pending.clear();
        return interrupted;
    }

    function settled() {
        clearTimeout(starting);
        revoke();
        initialized = true;
        ready();
    }

    function failed() {
        const interrupted = stop();
        if (disposed || suspended) return;
        if (!initialized) settled();
        else if (interrupted) reply(0, null);
    }

    function start() {
        if (disposed || suspended || worker) return;
        initialized = false;
        if (typeof Worker !== 'function' || typeof Blob !== 'function' ||
            typeof globalThis.URL?.createObjectURL !== 'function') {
            settled();
            return;
        }
        try {
            url = URL.createObjectURL(new Blob([script()], {type:'application/javascript'}));
            const active = worker = new Worker(url);
            active.onmessage = ({data}) => {
                if (worker !== active || disposed) return;
                if (data?.kind === 'ready' && !initialized) return settled();
                if (data?.kind !== 'res' || !initialized || data.fatal ||
                    !(data.frame instanceof ArrayBuffer)) return failed();
                const bytes = new Uint8Array(data.frame);
                const frame = decodeWireFrame(bytes, maxOutput);
                if (!frame.ok || (frame.kind !== WIRE_KIND_REPLY_OK && frame.kind !== WIRE_KIND_REPLY_ERR)) {
                    return failed();
                }
                if (!pending.has(frame.requestId)) return;
                clearTimeout(pending.get(frame.requestId));
                pending.delete(frame.requestId);
                reply(frame.requestId, bytes);
            };
            active.onerror = active.onmessageerror = () => { if (worker === active) failed(); };
            starting = setTimeout(() => { if (worker === active && !initialized) failed(); }, 5000);
            active.postMessage({kind:'init', module});
        } catch { failed(); }
    }

    function post(id, bytes) {
        if (!worker || !initialized || pending.has(id) || pending.size >= 32) return false;
        const request = decodeWireFrame(bytes, maxInput);
        if (!request.ok || request.kind !== WIRE_KIND_REQUEST || request.requestId !== id) return false;
        // Swift owns its memory. Transfer only this request, never the reactor buffer.
        const copy = bytes.slice();
        const active = worker;
        pending.set(id, setTimeout(() => {
            if (worker === active && pending.has(id)) failed();
        }, deadline));
        try {
            active.postMessage({kind:'req', frame:copy.buffer}, [copy.buffer]);
            return true;
        } catch {
            clearTimeout(pending.get(id));
            pending.delete(id);
            // Do not re-enter the reactor while it is posting another job.
            queueMicrotask(() => { if (worker === active) failed(); });
            return false;
        }
    }

    function hide() {
        if (disposed || suspended) return;
        suspended = true;
        if (stop()) reply(0, null);
    }
    function show() {
        if (!suspended || disposed) return;
        suspended = false;
        start();
    }
    globalThis.addEventListener?.('pagehide', hide);
    globalThis.addEventListener?.('pageshow', show);
    return {
        start, post,
        get active() { return initialized && !!worker; },
        get loading() { return !initialized; },
        dispose() {
            disposed = true;
            globalThis.removeEventListener?.('pagehide', hide);
            globalThis.removeEventListener?.('pageshow', show);
            stop();
        }
    };
}
