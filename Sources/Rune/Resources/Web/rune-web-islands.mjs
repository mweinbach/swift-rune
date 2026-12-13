import { guardRuneExports } from './rune-web-panic.mjs';

// One WASI instance owns one exchange buffer, executor and app entry point.
// Scoped exports isolate the selected canvas and its retained textures. Never
// hold the selection across a promise, including a GPU completion callback.
export function selectRuneIsland(wasm, slot) {
    const exports = {};
    for (const [name, value] of Object.entries(wasm)) {
        if (typeof value !== 'function' || name === 'rune_web_buffer') {
            exports[name] = value;
        } else if (name === '__main_void' || name === 'rune_web_enable') {
            // Startup belongs to the primary. Swift has created this app.
            exports[name] = () => 0;
        } else {
            exports[name] = (...args) => {
                const previous = wasm.rune_web_select_canvas(slot);
                if (previous < 0) return 0; // late timer, decoder, or device completion
                try { return value(...args); }
                finally { wasm.rune_web_select_canvas(previous); }
            };
        }
    }
    return { exports };
}

// Each DOM island owns its own renderer, listeners, accessibility root and
// frame clock. A failed secondary mount never disposes the page reactor.
export function mountRuneIslands(canvas, instance, options, mount) {
    const raw = instance.exports;
    if (!raw.rune_web_islands || !raw.rune_web_select_canvas) return mount(canvas, instance, options);
    // The queue and canvas selector also call into the shared guest. Guard
    // them before an island's finally block can re-enter a trapped instance.
    const wasm = guardRuneExports(raw);
    const siblings = new Map();
    const decoder = new TextDecoder();
    const services = {};
    let closed = false, posted = false;
    function retire(slot) {
        const sibling = siblings.get(slot);
        if (sibling) {
            siblings.delete(slot);
            // A retired slot must not keep page readiness waiting on a
            // font request or GPU promise that may never resolve.
            sibling.retired();
            sibling.child.dispose();
        }
    }
    function failed(slot, id, error) {
        if (closed) return;
        if (wasm.rune_web_island_failed) {
            const bytes = new TextEncoder().encode('cannot mount web island #' + id + ': ' + (error?.message || String(error)));
            const ptr = wasm.rune_web_buffer(bytes.length);
            if (ptr) {
                new Uint8Array(wasm.memory.buffer, ptr, bytes.length).set(bytes);
                wasm.rune_web_island_failed(slot, bytes.length);
            } else wasm.rune_web_island_ready(slot, 0);
        } else wasm.rune_web_island_ready(slot, 0);
        retire(slot);
        requestSync();
        console.warn('Rune could not mount canvas #' + id, error);
    }
    function drain() {
        posted = false;
        const ready = [];
        if (closed) return ready;
        const length = wasm.rune_web_islands();
        if (length <= 0) return ready;
        const bytes = new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), length);
        const commands = JSON.parse(decoder.decode(bytes));
        for (const {kind, slot, canvasId, message} of commands) {
            if (kind === 'failure') {
                console.error('Rune could not mount canvas #' + canvasId, message);
            } else if (kind === 'unmount') {
                retire(slot);
            } else if (kind === 'redraw') {
                siblings.get(slot)?.child.requestRedraw();
            } else if (kind === 'mount') {
                try {
                    const doc = services.canvas.ownerDocument;
                    const target = doc.getElementById(canvasId);
                    if (!(target instanceof doc.defaultView.HTMLCanvasElement)) throw Error('Missing Rune canvas');
                    if (target.hasAttribute('data-rune-canvas')) throw Error('Already mounted');
                    const child = mount(target, selectRuneIsland(wasm, slot),
                        { ...options, resizeTo: undefined }, { requestSync, services, child: true });
                    let retired;
                    const cancelled = new Promise(resolve => { retired = resolve; });
                    const entry = {child, retired};
                    siblings.set(slot, entry);
                    const startup = child.ready.then(() => {
                        if (closed || siblings.get(slot) !== entry) return;
                        wasm.rune_web_island_ready(slot, 1);
                        requestSync();
                    }, error => {
                        if (siblings.get(slot) === entry) failed(slot, canvasId, error);
                    });
                    ready.push(Promise.race([startup, cancelled]));
                } catch (error) { failed(slot, canvasId, error); }
            }
        }
        return ready;
    }
    function requestSync() {
        if (closed || posted) return;
        posted = true;
        queueMicrotask(() => { if (posted) drain(); });
    }
    function disposeChildren() {
        if (closed) return;
        closed = true;
        for (const slot of Array.from(siblings.keys())) retire(slot);
    }
    const main = mount(canvas, instance, options, { requestSync, services, disposeChildren });
    const initial = drain();
    let cancel;
    const cancelled = new Promise(resolve => { cancel = resolve; });
    const startup = Promise.all([main.ready, ...initial]).then(() => {});
    return {
        dispose() {
            if (closed) return;
            disposeChildren();
            main.dispose();
            cancel();
        },
        ready: Promise.race([startup, cancelled]),
        requestRedraw: main.requestRedraw,
        nativeViewElement: main.nativeViewElement,
        hasNativeViewFocus: main.hasNativeViewFocus,
        mediaElement: main.mediaElement,
        get renderer() { return main.renderer; }
    };
}
