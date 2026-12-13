// Canvas fallback for runs outside the installed SFNT/WOFF2 families.
// The Swift bridge shares the strip budget and UTF-16 prefix calculations
// with the direct Canvas API while keeping each reactor's own text context.
let context = null;
// The state last set: setting a font costs a parse each time.
let last = '';

// Maximum horizontal strip width and decoded RGBA byte budget per `getImageData` readback.
const STRIP_MAX_W = 2048;
const STRIP_MAX_BYTES = 2 * 1024 * 1024;
const MAX_BATCH_GLYPHS = 128;

export function canvasStripWidth(height) {
    return height > 0 ? Math.min(STRIP_MAX_W, Math.floor(STRIP_MAX_BYTES / (4 * height))) : 0;
}

// Cache only independent whitespace advances. Kerning, ligatures and marks
// still use the complete contextual prefix. Each reactor owns its samples.
export class CanvasSpaceCache {
    #generation;
    #batch;
    #metrics = new Map();

    measure(context, line, generation, batch) {
        if (generation !== this.#generation || batch !== this.#batch) {
            this.#metrics.clear();
            this.#generation = generation;
            this.#batch = batch;
        }
        const text = line.text;
        if (text.length > 32 || !/^\s+$/u.test(text)) return context.measureText(text);
        const key = JSON.stringify([line.font, line.direction, line.lang, line.kerning, text]);
        const known = this.#metrics.get(key);
        if (known !== undefined) return known;
        const value = context.measureText(text);
        if (Number.isFinite(value.width)) {
            if (this.#metrics.size >= 512) this.#metrics.clear();
            this.#metrics.set(key, value);
        }
        return value;
    }
}

function createCanvas2d() {
    if (typeof globalThis.OffscreenCanvas === 'function') {
        try {
            const ctx = new globalThis.OffscreenCanvas(64, 64).getContext('2d', { willReadFrequently: true });
            if (ctx) return ctx;
        } catch {}
    }
    if (typeof globalThis.document?.createElement === 'function') {
        const canvas = globalThis.document.createElement('canvas');
        canvas.width = 64;
        canvas.height = 64;
        return canvas.getContext?.('2d', { willReadFrequently: true }) ?? null;
    }
    return null;
}

function setup(font, rtl, lang) {
    context ??= createCanvas2d();
    const c = context;
    if (!c) return null;
    const state = JSON.stringify([font, rtl, lang]);
    if (state === last) return c;
    last = state;
    c.font = font;
    c.direction = rtl ? 'rtl' : 'ltr';
    if ('lang' in c) c.lang = lang || 'inherit';
    c.textAlign = 'left';
    c.textBaseline = 'alphabetic';
    c.fontKerning = 'normal';
    return c;
}

// Test-only hook so unit tests can reset cached canvas state cleanly between scenarios.
export function _resetCanvasForTests() {
    context = null;
    last = '';
}

// The width of each prefix of `text` that ends at the UTF-16 offsets `ends`, in px.
export function measurePrefixes(font, text, rtl, lang, ends) {
    return measureRun(font, text, rtl, lang, [0, text.length, ends.length], ends);
}

// Batched prefix measurements across all words/spaces of one run in a single JS call.
// `spans` holds triples `[startUtf16, endUtf16, prefixCount]`; `ends` holds the UTF-16 prefix
// lengths relative to each span's `startUtf16`.
export function measureRun(font, text, rtl, lang, spans, ends) {
    return measureCanvasRun(setup(font, rtl, lang), text, spans, ends);
}

export function measureCanvasRun(c, text, spans, ends) {
    const out = new Float64Array(ends.length);
    if (!c || ends.length === 0) return out;
    let outIdx = 0;
    for (let s = 0; s + 2 < spans.length; s += 3) {
        const start = spans[s];
        const count = spans[s + 2];
        for (let k = 0; k < count && outIdx < ends.length; k++, outIdx++) {
            out[outIdx] = c.measureText(text.slice(start, start + ends[outIdx])).width;
        }
    }
    return out;
}

// Direct API records use a 20-byte LE header [w, h, left, top, color]
// followed by coverage bytes or premultiplied RGBA. Empty batch entries
// have only a zero header. A single empty glyph has no record at all.
export function rasterize(font, text, rtl, lang, phase) {
    const packed = rasterizeBatch(font, rtl, lang, text, [text.length], [phase]);
    return packed.length > 20 ? packed : new Uint8Array(0);
}

export function rasterizeBatch(font, rtl, lang, texts, textEnds, phases) {
    const count = textEnds.length;
    if (count === 0) return new Uint8Array(0);
    const c = setup(font, rtl, lang);
    if (!c) return new Uint8Array(count * 20);

    const items = new Array(count);
    let prevEnd = 0;
    for (let i = 0; i < count; i++) {
        const end = textEnds[i];
        const slice = texts.slice(prevEnd, end);
        prevEnd = end;
        const phase = phases[i] ?? 0;
        const m = c.measureText(slice);
        const left = Math.floor(phase - m.actualBoundingBoxLeft) - 1;
        const right = Math.ceil(phase + m.actualBoundingBoxRight) + 1;
        const top = Math.ceil(m.actualBoundingBoxAscent) + 1;
        const bottom = Math.ceil(m.actualBoundingBoxDescent) + 1;
        const w = right - left, h = top + bottom;
        const valid = (w > 2 && h > 2) && w <= 4096 && h <= 4096;
        items[i] = { slice, phase, left, top, w: valid ? w : 0, h: valid ? h : 0, gx: 0, color: false, data: null };
    }

    // Partition valid glyphs into horizontal strips bounded by `STRIP_MAX_W` and
    // `STRIP_MAX_BYTES`. Glyphs wider than `STRIP_MAX_W` (up to 4096 px) get a dedicated solo strip.
    const strips = [];
    let cur = [], stripW = 0, stripH = 0;
    let maxStripW = 0, maxStripH = 0;
    const pushStrip = (stripItems, w, h) => {
        strips.push({ items: stripItems, w, h });
        if (w > maxStripW) maxStripW = w;
        if (h > maxStripH) maxStripH = h;
    };
    for (let i = 0; i < count; i++) {
        const it = items[i];
        if (it.w === 0) continue;
        if (it.w > STRIP_MAX_W) {
            if (cur.length > 0) {
                pushStrip(cur, stripW, stripH);
                cur = [];
                stripW = 0;
                stripH = 0;
            }
            it.gx = 0;
            pushStrip([it], it.w, it.h);
            continue;
        }
        const nextW = stripW + it.w;
        const nextH = it.h > stripH ? it.h : stripH;
        if (cur.length > 0 && (cur.length >= MAX_BATCH_GLYPHS || nextW > canvasStripWidth(nextH))) {
            pushStrip(cur, stripW, stripH);
            cur = [];
            stripW = 0;
            stripH = 0;
        }
        it.gx = stripW;
        cur.push(it);
        stripW += it.w;
        if (it.h > stripH) stripH = it.h;
    }
    if (cur.length > 0) {
        pushStrip(cur, stripW, stripH);
    }

    if (maxStripW > 0 && maxStripH > 0) {
        const canvas = c.canvas;
        if (canvas.width < maxStripW || canvas.height < maxStripH) {
            canvas.width = Math.max(canvas.width, maxStripW);
            canvas.height = Math.max(canvas.height, maxStripH);
            last = '';
            setup(font, rtl, lang);
        }
        for (let s = 0; s < strips.length; s++) {
            const strip = strips[s];
            c.clearRect(0, 0, strip.w, strip.h);
            c.fillStyle = '#fff';
            for (let k = 0; k < strip.items.length; k++) {
                const it = strip.items[k];
                c.fillText(it.slice, it.gx + it.phase - it.left, it.top);
            }
            const rgba = c.getImageData(0, 0, strip.w, strip.h).data;
            const stride = strip.w * 4;
            for (let k = 0; k < strip.items.length; k++) {
                const it = strip.items[k];
                let color = false, any = false;
                for (let row = 0; row < it.h; row++) {
                    const rowBase = row * stride + it.gx * 4;
                    for (let col = 0; col < it.w; col++) {
                        const p = rowBase + col * 4;
                        const a = rgba[p + 3];
                        if (a === 0) continue;
                        any = true;
                        if (a > 48 && Math.min(rgba[p], rgba[p + 1], rgba[p + 2]) < 200) {
                            color = true;
                            break;
                        }
                    }
                    if (color) break;
                }
                if (!any) {
                    it.w = 0;
                    it.h = 0;
                    continue;
                }
                it.color = color;
                const payload = new Uint8Array(color ? it.w * it.h * 4 : it.w * it.h);
                if (color) {
                    let dst = 0;
                    for (let row = 0; row < it.h; row++) {
                        const rowBase = row * stride + it.gx * 4;
                        for (let col = 0; col < it.w; col++) {
                            const p = rowBase + col * 4;
                            const a = rgba[p + 3];
                            payload[dst++] = (rgba[p] * a + 127) / 255;
                            payload[dst++] = (rgba[p + 1] * a + 127) / 255;
                            payload[dst++] = (rgba[p + 2] * a + 127) / 255;
                            payload[dst++] = a;
                        }
                    }
                } else {
                    let dst = 0;
                    for (let row = 0; row < it.h; row++) {
                        const rowBase = row * stride + it.gx * 4;
                        for (let col = 0; col < it.w; col++) {
                            payload[dst++] = rgba[rowBase + col * 4 + 3];
                        }
                    }
                }
                it.data = payload;
            }
        }
        if (canvas.width > STRIP_MAX_W || canvas.height > STRIP_MAX_W) {
            canvas.width = Math.min(canvas.width, STRIP_MAX_W);
            canvas.height = Math.min(canvas.height, STRIP_MAX_W);
            last = '';
        }
    }

    let totalBytes = count * 20;
    for (let i = 0; i < count; i++) {
        if (items[i].data) totalBytes += items[i].data.length;
    }
    const out = new Uint8Array(totalBytes);
    const view = new DataView(out.buffer);
    let offset = 0;
    for (let i = 0; i < count; i++) {
        const it = items[i];
        if (!it.data) {
            offset += 20;
            continue;
        }
        view.setInt32(offset, it.w, true);
        view.setInt32(offset + 4, it.h, true);
        view.setInt32(offset + 8, it.left, true);
        view.setInt32(offset + 12, it.top, true);
        view.setInt32(offset + 16, it.color ? 1 : 0, true);
        out.set(it.data, offset + 20);
        offset += 20 + it.data.length;
    }
    return out;
}
