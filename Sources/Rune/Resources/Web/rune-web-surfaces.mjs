// JS object leases for WASI native surfaces. Only identifiers, dimensions and
// sampling metadata enter linear memory. Pixel data stays with the browser.
const registrations = new Map();
let exposed;
const decoder = new TextDecoder();

function lookup(id) {
    if (typeof id !== 'string' || !id) throw new Error('rune.surface(id) requires a non-empty string');
    const entry = registrations.get(id);
    if (!entry) throw new Error('rune.surface("' + id + '") is not registered');
    function current() {
        if (registrations.get(id) !== entry) throw new Error('rune.surface("' + id + '") was unregistered');
        return entry;
    }
    return {
        push(frame) {
            const error = current().onPush(frame);
            if (typeof error === 'string' && error) throw new Error(error);
        },
        clear() { current().onClear(); }
    };
}

// A page may host multiple reactors and may have its own rune properties.
// Restore the previous lookup only if the page still has our installation.
function expose() {
    if (exposed) return;
    try {
        const previous = globalThis.rune;
        const namespace = previous && (typeof previous === 'object' || typeof previous === 'function')
            ? previous : (globalThis.rune = {});
        const property = Object.getOwnPropertyDescriptor(namespace, 'surface');
        Object.defineProperty(namespace, 'surface', {value: lookup, configurable: true, writable: true, enumerable: true});
        exposed = { namespace, property, previous };
    } catch {}
}

function withdraw() {
    if (registrations.size || !exposed) return;
    const { namespace, property, previous } = exposed;
    exposed = null;
    try {
        if (globalThis.rune !== namespace || namespace.surface !== lookup) return;
        if (property) Object.defineProperty(namespace, 'surface', property);
        else delete namespace.surface;
        if (previous !== namespace && !Reflect.ownKeys(namespace).length) {
            if (previous === undefined) delete globalThis.rune;
            else globalThis.rune = previous;
        }
    } catch {}
}

export function installSurface(id, onPush, onClear) {
    if (typeof id !== 'string' || !id) throw new Error('web surface id must not be empty');
    const entry = { onPush, onClear };
    registrations.set(id, entry);
    expose();
    return () => {
        if (registrations.get(id) === entry) registrations.delete(id);
        withdraw();
    };
}

const kinds = ['VideoFrame', 'ImageBitmap', 'HTMLCanvasElement', 'OffscreenCanvas', 'HTMLVideoElement'];

function closeObject(frame) {
    try { frame.close(); } catch {}
}

function imageSize(frame, kind) {
    if (kind === 0) {
        if (frame.displayWidth > 0 && frame.displayHeight > 0) return [frame.displayWidth, frame.displayHeight];
        return [frame.codedWidth, frame.codedHeight];
    }
    if (kind === 4) {
        if (frame.readyState < 2) throw new Error('HTMLVideoElement frame is not yet decoded');
        return [frame.videoWidth, frame.videoHeight];
    }
    return [frame.width, frame.height];
}

function describe(frame, realm) {
    const kind = kinds.findIndex(name =>
        (typeof realm?.[name] === 'function' && frame instanceof realm[name]) ||
        (typeof globalThis[name] === 'function' && frame instanceof globalThis[name]));
    if (kind < 0) throw new Error('Expected VideoFrame, ImageBitmap, HTMLCanvasElement, OffscreenCanvas, or HTMLVideoElement');
    try {
        const [width, height] = imageSize(frame, kind);
        if (![width, height].every(d => Number.isInteger(d) && d > 0 && d <= 8192)) {
            throw new Error('Web external image dimensions must be within 1...8192');
        }
        return { frame, kind, width, height, close: kind === 0, error: 0 };
    } catch (error) {
        if (kind === 0) closeObject(frame);
        throw error;
    }
}

export function createRuneSurfaceHost(wasm, { doc = globalThis.document, wake = () => {}, mediaElement } = {}) {
    if (!wasm.rune_web_surface_next || !wasm.rune_web_surface_push || !wasm.rune_web_surface_clear) return null;
    const handles = new Map(), objects = new Map(), reports = new Map();
    let next = 0, staging, disposed = false;

    function read(length) {
        const offset = wasm.rune_web_buffer(0);
        return decoder.decode(new Uint8Array(wasm.memory.buffer, offset, length));
    }

    function release(id, close) {
        const entry = objects.get(id);
        objects.delete(id);
        reports.delete(id);
        if (entry && close && entry.kind < 2) closeObject(entry.frame);
    }

    function push(token, frame) {
        const entry = describe(frame, doc?.defaultView);
        do { next = (next + 1) >>> 0; } while (!next || objects.has(next));
        const id = next;
        objects.set(id, entry);
        try {
            const status = wasm.rune_web_surface_push(token, id, entry.kind, entry.width, entry.height);
            if (!(status > 0)) throw new Error(status < -1 ? read(-status - 1) : 'Web surface is unavailable');
            entry.close = Boolean(status & 2);
        } catch (error) {
            release(id, entry.close);
            throw error;
        }
        drain();
        wake();
    }

    function clear(token) {
        if (!wasm.rune_web_surface_clear(token)) throw new Error('Web surface is unavailable');
        drain();
        wake();
    }

    function drain() {
        if (disposed) return;
        // No callbacks into WASM while a render pass still uses views into its
        // memory. Error reporting can allocate and grow that memory.
        for (const [id, report] of reports) wasm.rune_web_surface_error?.(id, ...report);
        reports.clear();
        const length = wasm.rune_web_surface_next();
        if (length < 0) throw new Error(length < -1 ? read(-length - 1) : 'Web surface command failed');
        if (!length) return;
        for (const command of JSON.parse(read(length))) {
            const {action, token} = command;
            if (action === 'release') release(token, command.close);
            else if (action === 'install') {
                handles.get(token)?.();
                handles.set(token, installSurface(command.id, frame => push(token, frame), () => clear(token)));
            } else if (action === 'remove') {
                handles.get(token)?.();
                handles.delete(token);
            }
        }
    }

    function report(id, code, width = 0, height = 0) {
        const entry = objects.get(id);
        if (entry && entry.error !== code) {
            entry.error = code;
            reports.set(id, [code, width, height]);
        }
    }

    function current(id, width, height) {
        const entry = objects.get(id);
        if (!entry) return null;
        try {
            const [w, h] = imageSize(entry.frame, entry.kind);
            if (w === width && h === height) return entry;
            report(id, w && h ? 1 : 2, w, h);
        } catch { report(id, 2); }
        return null;
    }

    function textureSource(draw, webGPU) {
        const {externalID: id, width, height} = draw;
        const entry = current(id, width, height);
        if (!entry) return null;
        const {frame, kind} = entry;
        // GL does not apply pixel-store flips or premultiplication to ImageBitmap.
        const stage = !webGPU && (kind === 0 || kind === 3 || (kind === 1 && (draw.flipY || draw.premultipliedAlpha)));
        if (!stage) return frame;
        try {
            if (!staging) staging = doc?.createElement('canvas')?.getContext('2d');
            if (!staging) throw new Error('Missing WebGL staging canvas');
            const canvas = staging.canvas;
            if (canvas.width !== width || canvas.height !== height) {
                canvas.width = width;
                canvas.height = height;
            } else staging.clearRect(0, 0, width, height);
            staging.drawImage(frame, 0, 0, width, height);
            return canvas;
        } catch {
            report(id, 3, width, height);
            return null;
        }
    }

    function drawCanvas(ctx) {
        if (disposed || !ctx || !wasm.rune_web_surface_canvas) return false;
        const length = wasm.rune_web_surface_canvas();
        if (length <= 0) return false;
        let painted = false;
        for (const {externalID: id, videoElementID, plan, flipY, invert} of JSON.parse(read(length))) {
            const [w, h] = plan.srcSize;
            const source = id ? current(id, w, h)?.frame : mediaElement?.(videoElementID);
            if (!source || (!id && source.readyState < 2)) continue;
            ctx.save();
            try {
                ctx.beginPath();
                ctx.rect(...plan.clip);
                ctx.clip();
                ctx.globalAlpha = plan.alpha;
                ctx.imageSmoothingEnabled = plan.smoothing;
                if (invert) ctx.filter = 'invert(1)';
                ctx.transform(...plan.transform);
                if (flipY) ctx.scale(1, -1);
                ctx.drawImage(source, -w / 2, -h / 2, w, h);
                painted = true;
                if (id) report(id, 0, w, h);
            } catch {
                if (id) report(id, 3, w, h);
            } finally { ctx.restore(); }
        }
        return painted;
    }

    function dispose() {
        if (disposed) return;
        disposed = true;
        for (const remove of handles.values()) remove();
        handles.clear();
        for (const [id, entry] of objects) release(id, entry.close);
        staging = null;
    }

    return { drain, drawCanvas, textureSource, report, dispose, get registered() { return handles.size > 0; } };
}
