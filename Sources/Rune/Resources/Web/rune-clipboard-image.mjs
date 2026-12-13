// Adapted from rune/src/platform/web/platform.js (MIT, Copyright (c) 2026 Anomaly).
// Raw camera and texture rows go through the same PNG encoder in the module
// worker and in the time-sliced fallback. A canvas conversion would lose
// straight-alpha RGB, especially on transparent pixels.
function pngEncoderCore() {
    const CRC_TABLE = new Uint32Array(256);
    for (let n = 0; n < 256; n++) {
        let c = n;
        for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
        CRC_TABLE[n] = c >>> 0;
    }
    function crc32(parts) {
        let c = 0xffffffff;
        for (let p = 0; p < parts.length; p++) {
            const b = parts[p];
            for (let i = 0; i < b.length; i++) c = CRC_TABLE[(c ^ b[i]) & 0xff] ^ (c >>> 8);
        }
        return (c ^ 0xffffffff) >>> 0;
    }
    let srgbTables = null;
    function getSrgbTables() {
        if (srgbTables) return srgbTables;
        const STEPS = 4096;
        const dec = (s) => (s <= 0.04045 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4));
        const decode = new Float32Array(256);
        const up = new Float32Array(256);
        for (let i = 0; i < 256; i++) {
            decode[i] = dec(i / 255);
            up[i] = i === 255 ? Infinity : dec((i + 0.5) / 255);
        }
        const coarse = new Uint8Array(STEPS + 1);
        for (let i = 0; i <= STEPS; i++) {
            const t = i / STEPS;
            let lo = 0, hi = 256;
            while (lo < hi) {
                const mid = (lo + hi) >>> 1;
                if (up[mid] <= t) lo = mid + 1; else hi = mid;
            }
            coarse[i] = lo;
        }
        srgbTables = { decode, up, coarse, STEPS };
        return srgbTables;
    }
    function unpremulRow(src, srcOff, rowBytes, dst) {
        const { decode, up, coarse, STEPS } = getSrgbTables();
        for (let i = 0; i < rowBytes; i += 4) {
            const a = src[srcOff + i + 3];
            if (a === 255) {
                dst[i] = src[srcOff + i];
                dst[i + 1] = src[srcOff + i + 1];
                dst[i + 2] = src[srcOff + i + 2];
                dst[i + 3] = 255;
            } else if (a === 0) {
                dst[i] = 0; dst[i + 1] = 0; dst[i + 2] = 0; dst[i + 3] = 0;
            } else {
                const invA = 255 / a;
                for (let c = 0; c < 3; c++) {
                    let v = decode[src[srcOff + i + c]] * invA;
                    if (v < 0) v = 0; else if (v > 1) v = 1;
                    const b = coarse[(v * STEPS) | 0];
                    dst[i + c] = b + (v >= up[b] ? 1 : 0);
                }
                dst[i + 3] = a;
            }
        }
    }
    function writeU32(arr, off, v) {
        arr[off] = (v >>> 24) & 0xff;
        arr[off + 1] = (v >>> 16) & 0xff;
        arr[off + 2] = (v >>> 8) & 0xff;
        arr[off + 3] = v & 0xff;
    }
    function makeChunk(typeStr, data) {
        const type = new Uint8Array([typeStr.charCodeAt(0), typeStr.charCodeAt(1), typeStr.charCodeAt(2), typeStr.charCodeAt(3)]);
        const out = new Uint8Array(12 + data.length);
        writeU32(out, 0, data.length);
        out.set(type, 4);
        out.set(data, 8);
        writeU32(out, 8 + data.length, crc32([type, data]));
        return out;
    }
    async function encodePng(width, height, rgba, premul, maxBytes, yieldBudgetMs) {
        const rowBytes = width * 4;
        if (width <= 0 || height <= 0 || rgba.byteLength !== rowBytes * height) {
            return { code: 'failed', error: 'invalid RGBA dimensions' };
        }
        // Fixed PNG overhead: 8 sig + 25 IHDR + 13 sRGB + 12 IDAT header/crc + 12 IEND = 70 B.
        const OVERHEAD = 70;
        if (maxBytes <= OVERHEAD) return { code: 'too_large', error: 'image exceeds clipboard size limits' };
        const cs = new CompressionStream('deflate');
        const writer = cs.writable.getWriter();
        const reader = cs.readable.getReader();
        const idatParts = [];
        let idatLen = 0;
        let tooLarge = false;
        const readDone = (async () => {
            while (true) {
                const { value, done } = await reader.read();
                if (done) break;
                idatLen += value.byteLength;
                if (idatLen + OVERHEAD > maxBytes) {
                    tooLarge = true;
                    await reader.cancel();
                    break;
                }
                idatParts.push(value);
            }
        })();
        const stripRows = Math.max(1, Math.min(height, Math.floor((256 * 1024) / (rowBytes + 1)) || 1));
        const straightBuf = premul ? new Uint8Array(rowBytes) : null;
        let sliceStart = yieldBudgetMs > 0 ? performance.now() : 0;
        try {
            for (let y = 0; y < height && !tooLarge; y += stripRows) {
                const rows = Math.min(stripRows, height - y);
                const strip = new Uint8Array(rows * (rowBytes + 1));
                for (let r = 0; r < rows; r++) {
                    const srcOff = (y + r) * rowBytes;
                    let src = rgba;
                    let off = srcOff;
                    if (premul) {
                        unpremulRow(rgba, srcOff, rowBytes, straightBuf);
                        src = straightBuf;
                        off = 0;
                    }
                    const dstOff = r * (rowBytes + 1);
                    strip[dstOff] = 1; // PNG Sub filter
                    strip[dstOff + 1] = src[off];
                    strip[dstOff + 2] = src[off + 1];
                    strip[dstOff + 3] = src[off + 2];
                    strip[dstOff + 4] = src[off + 3];
                    for (let i = 4; i < rowBytes; i++) {
                        strip[dstOff + 1 + i] = (src[off + i] - src[off + i - 4]) & 0xff;
                    }
                }
                await writer.write(strip);
                if (yieldBudgetMs > 0 && performance.now() - sliceStart >= yieldBudgetMs) {
                    await new Promise((res) => setTimeout(res, 0));
                    sliceStart = performance.now();
                }
            }
            if (tooLarge) { await writer.abort().catch(() => {}); } else { await writer.close(); }
        } catch (e) {
            if (!tooLarge) throw e;
        }
        await readDone;
        if (tooLarge) return { code: 'too_large', error: 'image exceeds clipboard size limits' };
        const ihdrData = new Uint8Array(13);
        writeU32(ihdrData, 0, width);
        writeU32(ihdrData, 4, height);
        ihdrData[8] = 8; ihdrData[9] = 6; // 8-bit RGBA
        const sig = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
        const ihdr = makeChunk('IHDR', ihdrData);
        const srgb = makeChunk('sRGB', new Uint8Array([0]));
        const iend = new Uint8Array([0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82]);
        const idatType = new Uint8Array([0x49, 0x44, 0x41, 0x54]);
        const total = sig.length + ihdr.length + srgb.length + 12 + idatLen + iend.length;
        if (total > maxBytes) return { code: 'too_large', error: 'image exceeds clipboard size limits' };
        const png = new Uint8Array(total);
        let pos = 0;
        png.set(sig, pos); pos += sig.length;
        png.set(ihdr, pos); pos += ihdr.length;
        png.set(srgb, pos); pos += srgb.length;
        writeU32(png, pos, idatLen); pos += 4;
        png.set(idatType, pos); pos += 4;
        const idatStart = pos - 4;
        for (let i = 0; i < idatParts.length; i++) {
            png.set(idatParts[i], pos);
            pos += idatParts[i].byteLength;
        }
        writeU32(png, pos, crc32([png.subarray(idatStart, pos)])); pos += 4;
        png.set(iend, pos);
        return { png };
    }
    return { encodePng };
}

let core;
export function encodeRows(width, height, bytes, premul, maxBytes, budgetMs) {
    core ??= pngEncoderCore();
    return core.encodePng(width, height, bytes, premul, maxBytes, budgetMs);
}

export async function encodePngAsync(width, height, bytes, premul, maxBytes, signal) {
    if (!Number.isSafeInteger(width) || !Number.isSafeInteger(height) || width <= 0 || height <= 0 ||
        width * height > 64 * 1024 * 1024 || bytes?.byteLength !== width * height * 4) {
        return { code: 'failed', error: 'Invalid clipboard image dimensions' };
    }
    // Use a module worker with a stable source URL. No blob: permission or
    // dynamically compiled code is required. Transfer only a private copy.
    let worker;
    try {
        if (typeof Worker === 'function') {
            worker = new Worker(new URL('./rune-clipboard-worker.mjs', import.meta.url), { type: 'module' });
        }
    } catch {}
    if (!worker) return encodeRows(width, height, bytes, premul, maxBytes, 6);

    const owned = bytes.buffer instanceof ArrayBuffer && bytes.byteLength === bytes.buffer.byteLength
        ? bytes : new Uint8Array(bytes);
    let abort;
    try {
        return await new Promise(resolve => {
            abort = () => resolve({ code: 'cancelled', error: 'Clipboard write ended' });
            if (signal?.aborted) return abort();
            signal?.addEventListener('abort', abort, { once: true });
            worker.onmessage = event => resolve(event.data);
            worker.onmessageerror = () => resolve({ fallback: true });
            worker.onerror = event => {
                event.preventDefault();
                resolve({ fallback: true });
            };
            worker.postMessage({ width, height, bytes: owned, premul, maxBytes }, [owned.buffer]);
        });
    } catch {
        return { fallback: true };
    } finally {
        signal?.removeEventListener('abort', abort);
        worker.terminate();
    }
}

// Reserve ClipboardItem before the activation event returns. Defer reading
// the pending image until a later turn so a denied write needs no encoding.
export async function writeClipboardImage(extract, checkOutcome, maxBytes, win = globalThis, signal) {
    const clipboard = win.navigator?.clipboard;
    if (typeof clipboard?.write !== 'function') throw new Error('Clipboard image write requires HTTPS and Clipboard.write.');
    if (typeof win.ClipboardItem !== 'function') throw new Error('ClipboardItem is unavailable in this browser.');
    const controller = new AbortController();
    const abort = () => controller.abort();
    signal?.addEventListener('abort', abort, { once: true });
    const cancelled = () => signal?.aborted || controller.signal.aborted;
    const provide = async () => {
        if (cancelled()) throw new Error('Clipboard write ended');
        const output = extract(typeof CompressionStream === 'function');
        if (!output || output.error) throw new Error(output?.error || 'Image copy aborted.');
        let png = output.png;
        if (!png && output.bytes) {
            const { width, height, bytes, premul } = output;
            let encoded = await encodePngAsync(width, height, bytes, !!premul, maxBytes, controller.signal);
            if (cancelled()) throw new Error('Clipboard write ended');
            if (encoded.fallback) {
                // A failed worker may already own the previous ArrayBuffer.
                const retry = extract(true);
                if (!retry?.bytes) throw new Error(retry?.error || 'Image copy aborted.');
                encoded = await encodeRows(retry.width, retry.height, retry.bytes, !!retry.premul, maxBytes, 6);
            }
            if (cancelled()) throw new Error('Clipboard write ended');
            if (!encoded.png) {
                checkOutcome(encoded.code || 'failed');
                throw new Error(encoded.error || 'PNG encode failed.');
            }
            png = encoded.png;
        }
        if (!png?.byteLength) throw new Error('Image copy aborted.');
        if (png.byteLength > maxBytes) {
            checkOutcome('too_large');
            throw new Error('Image exceeds clipboard size limits');
        }
        if (!checkOutcome('')) throw new Error('Clipboard copy superseded');
        return new Blob([png], { type: 'image/png' });
    };
    let timer;
    const blob = new Promise((resolve, reject) => {
        timer = setTimeout(() => {
            timer = null;
            provide().then(resolve, reject);
        }, 0);
        controller.signal.addEventListener('abort', () => {
            if (timer !== null) clearTimeout(timer);
            reject(new Error('Clipboard write ended'));
        }, { once: true });
    });
    // A permission refusal can reject the write without consuming this promise.
    blob.catch(() => {});
    try {
        if (cancelled()) throw new Error('Clipboard write ended');
        return await clipboard.write([new win.ClipboardItem({ 'image/png': blob })]);
    } finally {
        signal?.removeEventListener('abort', abort);
        controller.abort();
    }
}
