// The Swift reactor owns the loading state machine. Keep only the browser
// objects here, one set per reactor, shared by all islands in its memory.
import { fetchRuneGuest } from './rune-web-guest.mjs';
import { wakeRuneBrowser } from './rune-web-wake.mjs';

const instances = new WeakMap();
const decoder = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true});
const maximumBytes = 16 * 1024 * 1024;
const functions = ['alloc', 'dealloc', 'out_ptr', 'render_scene', 'render_svg', 'is_supported'];

export function validateMermaidModule(module) {
    const exports = new Map(WebAssembly.Module.exports(module).map(item => [item.name, item.kind]));
    return exports.get('memory') === 'memory' && functions.every(name => exports.get(name) === 'function') &&
        WebAssembly.Module.imports(module).every(item => item.module === 'env' && item.kind === 'function' &&
            (item.name === 'measure_text' || item.name === 'measure_lines'));
}

export function validateMermaidHeader(bytes) {
    return bytes.byteLength >= 8 && bytes.byteLength <= maximumBytes && bytes[0] === 0 &&
        bytes[1] === 0x61 && bytes[2] === 0x73 && bytes[3] === 0x6d;
}

function download(url, signal) {
    return fetchRuneGuest(url, signal, maximumBytes, validateMermaidHeader, validateMermaidModule);
}

function checked(memory, pointer, length) {
    const start = pointer >>> 0, size = length >>> 0, buffer = memory.buffer;
    if (start > buffer.byteLength || size > buffer.byteLength - start) throw new RangeError('Invalid Mermaid buffer');
    return new Uint8Array(buffer, start, size);
}

export function createRuneMermaidImports(getMemory, getExports, load = download) {
    let request, module, guest, measure, output;
    let disposed = false;

    function clear() {
        request?.abort();
        request = module = guest = measure = output = null;
    }

    function dispose() {
        disposed = true;
        clear();
    }

    function start(memory, attempt, url) {
        clear();
        const controller = new AbortController();
        request = controller;
        instances.set(memory, dispose);
        const finished = result => {
            if (disposed || request !== controller) return;
            request = null;
            module = result;
            getExports?.()?.rune_web_mermaid_ready?.(attempt, result ? 1 : 0);
            wakeRuneBrowser(memory);
        };
        Promise.resolve().then(() => load(url, controller.signal)).then(finished, () => finished(null));
    }

    // The guest and the reactor can grow their memories during calls. Save
    // addresses and copy through fresh views, never retaining a detached view.
    function measureText(text, length, spans, count, style) {
        if (!guest || measure || (length >>> 0) > 65536 || (count >>> 0) > 4096) return 0n;
        measure = {text, length, spans, count, style};
        try { return getExports?.()?.rune_web_mermaid_measure?.(0, length, count) ?? 0n; }
        catch { return 0n; }
        finally { measure = null; }
    }

    function measureLines(text, length, style, out, capacity) {
        if (!guest || measure || (length >>> 0) > 65536) return 0;
        const count = Math.min(capacity >>> 0, 4096);
        measure = {text, length, style, out, capacity: count};
        try { return Number(getExports?.()?.rune_web_mermaid_measure?.(1, length, count) ?? 0); }
        catch { return 0; }
        finally { measure = null; }
    }

    function copyMeasurement(memory, ptr, size) {
        const bytes = 24 + measure.length + (measure.count ?? 0) * 12;
        if (size !== bytes) return -1;
        const local = checked(memory, ptr, bytes);
        local.set(checked(guest.memory, measure.style, 24));
        local.set(checked(guest.memory, measure.text, measure.length), 24);
        if (measure.count) local.set(checked(guest.memory, measure.spans, measure.count * 12), 24 + measure.length);
        return bytes;
    }

    function withBuffer(memory, start, size, body) {
        if (size === 0) return body(0);
        const ptr = guest.alloc(size) >>> 0;
        if (!ptr) throw new Error('Mermaid guest allocation failed');
        try {
            checked(guest.memory, ptr, size).set(checked(memory, start, size));
            return body(ptr);
        } finally {
            guest.dealloc(ptr, size);
        }
    }

    // Operation numbers follow MermaidBrowser.Operation. A failure discards
    // only the instantiated guest so a later request can start a clean one.
    function mermaid(op, arg, src, srcLen, style, styleLen, out, capacity) {
        if (disposed) return -1;
        try {
            const memory = getMemory();
            if (measure) {
                if (op === 6) return copyMeasurement(memory, out, capacity);
                if (op === 7 && measure.out !== undefined && capacity % 12 === 0 &&
                    capacity >= 0 && capacity <= measure.capacity * 12) {
                    checked(guest.memory, measure.out, capacity).set(checked(memory, out, capacity));
                    return capacity;
                }
                return -1;
            }
            if (op === 0) {
                start(memory, arg, decoder.decode(checked(memory, src, srcLen)));
                return 0;
            }
            if (op === 1) { clear(); return 0; }
            if (!module) return -1;
            if (!guest) guest = new WebAssembly.Instance(module, {env: {
                measure_text: measureText, measure_lines: measureLines
            }}).exports;
            if (op === 5) {
                const saved = output;
                output = null;
                if (!saved || saved.size !== capacity) return -1;
                checked(memory, out, capacity).set(checked(guest.memory, saved.ptr, saved.size));
                return capacity;
            }
            output = null;
            if (op < 2 || op > 4 || (srcLen >>> 0) > 524288 || (styleLen >>> 0) > 2101248) return -1;
            return withBuffer(memory, src, srcLen, text => {
                if (op === 2) return guest.is_supported(text, srcLen, Number(arg)) ? 1 : 0;
                return withBuffer(memory, style, styleLen, options => {
                    const fn = op === 3 ? guest.render_scene : guest.render_svg;
                    const size = fn(text, srcLen, options, styleLen, Number(arg)) >>> 0;
                    if (size === 0 || size > maximumBytes) throw new Error('Invalid Mermaid output size');
                    const ptr = guest.out_ptr() >>> 0;
                    checked(guest.memory, ptr, size);
                    output = {ptr, size};
                    return size;
                });
            });
        } catch {
            guest = output = null;
            return -1;
        }
    }
    return {mermaid};
}

export function disposeRuneMermaid(memory) {
    instances.get(memory)?.();
    instances.delete(memory);
}
