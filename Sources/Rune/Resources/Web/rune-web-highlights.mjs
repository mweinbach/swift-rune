// Browser lexer guest for RuneHighlights. Only the first dedicated language
// requests this module. Plain text and the universal lexer run entirely in Swift.
import { wakeRuneBrowser } from './rune-web-wake.mjs';
import { fetchRuneGuest } from './rune-web-guest.mjs';
import { createGuestWorker } from './rune-web-guest-worker.mjs';
import { buildHighlightsWorkerScript, isIdStartBytes, isIdContinueBytes, MAX_WORKER_REPLY_BYTES }
    from './rune-web-highlights-worker.mjs';

const maximumBytes = 4 * 1024 * 1024;
const trap = -2147483648;
const instances = new WeakMap();
const decoder = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true});

// Order is shared with Sources/RuneHighlights/BrowserLexer.swift.
const guestFunctions = [
    'liveStage', 'liveInitDoc', 'liveApplyEdits', 'liveRun', 'liveLineCount',
    'liveLineLen', 'liveLineByteLen', 'liveLineTextPtr', 'liveLineFlags',
    'liveLineTokPtr', 'liveLineTokCount', 'liveChangesPtr', 'liveStats',
    'highlight', 'highlightStream'
];

export function validateHighlightModule(module) {
    const exports = new Map(WebAssembly.Module.exports(module).map(item => [item.name, item.kind]));
    return exports.get('memory') === 'memory' && guestFunctions.every(name => exports.get(name) === 'function') &&
        WebAssembly.Module.imports(module).every(item => item.kind === 'function' && item.module === 'env' &&
            (item.name === 'is_id_start' || item.name === 'is_id_continue'));
}

export function validateHighlightHeader(bytes) {
    return bytes.byteLength >= 8 && bytes.byteLength <= maximumBytes && bytes[0] === 0 &&
        bytes[1] === 0x61 && bytes[2] === 0x73 && bytes[3] === 0x6d;
}

function fetchModule(url, signal) {
    return fetchRuneGuest(url, signal, maximumBytes, validateHighlightHeader, validateHighlightModule);
}

// Failed loads stay quiet until an explicit URL change. A stale fetch is
// ignored even when the environment cannot interrupt the actual download.
export function createHighlightLoader(ready, load = fetchModule, failed) {
    let url = 'highlights.wasm';
    let phase = 'unloaded', active = null, module = null;

    function start() {
        const attempt = new AbortController();
        const requested = url;
        phase = 'loading';
        active = attempt;
        Promise.resolve().then(() => load(requested, attempt.signal)).then(result => {
            if (attempt !== active) return;
            module = result;
            phase = 'ready';
            active = null;
            ready(result);
        }, () => {
            if (attempt !== active) return;
            phase = 'failed';
            active = null;
            failed?.();
        });
    }

    return {
        get url() { return url; },
        get phase() { return phase; },
        request() {
            if (phase === 'unloaded') start();
            return module;
        },
        setURL(value) {
            const next = value.trim();
            if (!next || next === url || phase === 'disposed') return;
            url = next;
            module = null;
            if (phase === 'loading') {
                active.abort();
                start();
            } else {
                phase = 'unloaded';
            }
        },
        dispose() {
            active?.abort();
            module = active = null;
            phase = 'disposed';
        }
    };
}

function checked(memory, pointer, length) {
    const start = pointer >>> 0, size = length >>> 0;
    const buffer = memory.buffer;
    if (start > buffer.byteLength || size > buffer.byteLength - start) throw new RangeError('Invalid syntax buffer');
    return new Uint8Array(buffer, start, size);
}

function instantiate(module) {
    let guest;
    guest = new WebAssembly.Instance(module, {env: {
        is_id_start: (ptr, len) => guest ? isIdStartBytes(new Uint8Array(guest.memory.buffer), ptr, len) : 0,
        is_id_continue: (ptr, len) => guest ? isIdContinueBytes(new Uint8Array(guest.memory.buffer), ptr, len) : 0,
    }}).exports;
    return guest;
}

export function createRuneHighlightImports(getMemory, ready, getExports) {
    const guests = new Map();
    let serial = 0, loader = null, worker, output;

    function highlights(id, op, a, b, c, ptr, length) {
        try {
            const memory = getMemory();
            if (!loader) {
                const notify = () => { ready?.(); wakeRuneBrowser(memory); };
                loader = createHighlightLoader(module => {
                    if (!getExports?.()?.rune_web_highlights_reply) return notify();
                    worker = createGuestWorker(module, {
                        script:buildHighlightsWorkerScript, maxInput:(4 << 20) + 8, maxOutput:MAX_WORKER_REPLY_BYTES,
                        deadline:250, ready:notify,
                        reply(id, bytes) {
                            output = bytes && {id, bytes};
                            try { getExports?.()?.rune_web_highlights_reply?.(id, bytes?.length ?? 0); }
                            finally { output = null; wakeRuneBrowser(memory); }
                        }
                    });
                    worker.start();
                }, undefined, notify);
                instances.set(memory, {loader, guests, stop() { worker?.dispose(); }});

            }
            if (op === 21) {
                const url = decoder.decode(checked(memory, ptr, length)).trim();
                if (url && url !== loader.url) {
                    worker?.dispose();
                    worker = output = null;
                    loader.setURL(url);
                }
                return 0;
            }
            if (op === 22) {
                if (!loader.request() || worker?.loading) return loader.phase === 'failed' ? -2 : -1;
                return worker?.active ? 1 : 0;
            }
            if (op === 23) return worker?.post(a >>> 0, checked(memory, ptr, length)) ? 1 : 0;
            if (op === 24) {
                if (output?.id !== (a >>> 0) || output.bytes.length !== length) return -1;
                checked(memory, ptr, length).set(output.bytes);
                output = null;
                return length;
            }
            if (op === 15) {
                const module = loader.request();
                if (!module) return 0;
                do { serial = serial % 0x7fffffff + 1; } while (guests.has(serial));
                guests.set(serial, instantiate(module));
                return serial;
            }
            if (op === 16) { guests.delete(id); return 0; }
            const guest = guests.get(id);
            if (!guest) return trap;
            if (op >= 0 && op < guestFunctions.length) {
                return guest[guestFunctions[op]](a, b, c) | 0;
            }
            if (op === 17) return guest.memory.buffer.byteLength;
            if (op === 18) return guest.memory.grow(a);
            if (op === 19 || op === 20) {
                const local = checked(memory, ptr, length);
                const remote = checked(guest.memory, a, length);
                if (op === 19) remote.set(local);
                else local.set(remote);
                return 0;
            }
            return trap;
        } catch { return trap; }
    }
    return {highlights};
}

export function disposeRuneHighlights(memory) {
    const entry = instances.get(memory);
    if (!entry) return;
    entry.stop();
    entry.loader.dispose();
    entry.guests.clear();
    instances.delete(memory);
}
