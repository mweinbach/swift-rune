// RuneEmbed's wire format is identical on a desktop pipe and in a browser.
// Reuse the compiled WebAssembly.Module, giving each canvas its own instance.
import { instantiateRuneBrowser, mountRuneBrowser } from './rune-web.mjs';
import { wakeRuneBrowser } from './rune-web-wake.mjs';

const canvases = new WeakSet();
const encoder = new TextEncoder();
const decoder = new TextDecoder();

function read(exports, n) {
    const pointer = exports.rune_embed_buffer(0);
    return decoder.decode(new Uint8Array(exports.memory.buffer, pointer, n));
}

function send(exports, operation, json, kind = 0) {
    if (typeof json !== 'string') throw new TypeError('Expected a JSON string');
    const data = encoder.encode(json);
    const pointer = exports.rune_embed_buffer(data.length);
    if (!pointer && data.length) throw new RangeError('Cannot allocate RuneEmbed request');
    new Uint8Array(exports.memory.buffer, pointer, data.length).set(data);
    const result = operation(data.length, kind);
    if (result < 0) throw new Error(read(exports, -result));
    return result !== 0;
}

export class JsEmbedHost {
    #api;
    #app;
    #canvas;
    #callback;
    #scheduled = false;

    /** Mount an initialized rune-embed-host WASI reactor on an existing canvas. */
    static mount(canvasID, instance, optionsJSON = '', onEvent = null, browser = {}) {
        const canvas = document.getElementById(canvasID);
        if (!canvasID.trim() || canvas?.tagName !== 'CANVAS') throw Error('Missing canvas ' + canvasID);
        if (canvases.has(canvas)) throw Error('Canvas is already mounted: ' + canvasID);
        if (onEvent != null && typeof onEvent !== 'function') throw TypeError('Expected an event callback');
        const api = instance.exports;
        if (!api.rune_embed_configure) throw Error('Expected a rune-embed-host reactor');
        const options = optionsJSON?.trim() ? JSON.parse(optionsJSON) : {};
        if (options == null || Array.isArray(options) || typeof options !== 'object') {
            throw TypeError('Invalid mount options JSON');
        }
        send(api, api.rune_embed_configure, JSON.stringify({ ...options, id: canvasID }));
        const host = new JsEmbedHost();
        host.#api = api;
        host.#canvas = canvas;
        host.#callback = onEvent;
        canvases.add(canvas);
        try {
            // Never call into WASI recursively while Swift is mutating the UI.
            // Only schedule callback drains after input and frame processing.
            const exports = { ...api };
            if (onEvent) {
                for (const name of ['rune_web_event', 'rune_web_cpu_frame', 'rune_web_frame', 'rune_web_scene']) {
                    if (!api[name]) continue;
                    exports[name] = (...args) => {
                        const result = api[name](...args);
                        host.#notify();
                        return result;
                    };
                }
            }
            host.#app = mountRuneBrowser(canvas, { exports }, browser);
            host.ready = host.#app.ready.catch(error => { host.unmount(); throw error; });
            return host;
        } catch (error) {
            host.unmount();
            throw error;
        }
    }

    /** Instantiate a fetched reactor or an already compiled module with a fresh WASI shim. */
    static async load(canvasID, source, wasi, optionsJSON, onEvent, browser, text) {
        const { instance } = await instantiateRuneBrowser(source, { wasi_snapshot_preview1: wasi.wasiImport }, text);
        wasi.initialize(instance);
        return this.mount(canvasID, instance, optionsJSON, onEvent, browser);
    }

    #notify() {
        if (!this.#callback || this.#scheduled) return;
        this.#scheduled = true;
        queueMicrotask(() => {
            this.#scheduled = false;
            const events = JSON.parse(this.drain_events());
            for (const event of events) {
                try { this.#callback(JSON.stringify(event)); }
                catch (error) { globalThis.reportError?.(error); }
            }
        });
    }

    send_tree(json) { this.#dispatch(json, 1); }
    apply_patch(json) { this.#dispatch(json, 2); }
    want_rects(json) { this.#dispatch(json, 3); }
    dispatch(json) { return this.#dispatch(json, 0); }

    #dispatch(json, kind) {
        if (!this.is_mounted()) return false;
        const accepted = send(this.#api, this.#api.rune_embed_dispatch, json, kind);
        if (accepted) wakeRuneBrowser(this.#api.memory);
        else this.unmount();
        return accepted;
    }

    drain_events() {
        const n = this.#api.rune_embed_drain();
        if (n < 0) throw new Error(read(this.#api, -n));
        return read(this.#api, n);
    }
    dropped_events() { return BigInt.asUintN(64, this.#api.rune_embed_dropped()); }
    is_mounted() { return !!this.#canvas && !!this.#api.rune_embed_mounted(); }

    unmount() {
        if (!this.#canvas) return;
        if (this.is_mounted()) send(this.#api, this.#api.rune_embed_dispatch, '{"cmd":"unmount"}');
        canvases.delete(this.#canvas);
        this.#canvas = null;
        this.#app?.dispose();
        this.#app = null;
        this.#notify();
    }
}
