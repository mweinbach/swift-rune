// Batched BGRA->RGBA dirty-rect upload, visualViewport-aligned underlay, scroll-shift helper,
// and quiet-window gating for CPU-first startup on the web (#1539, #1631, #1637, #2427, #2611).

const LITTLE_ENDIAN = new Uint8Array(new Uint32Array([1]).buffer)[0] === 1;

// Swizzles one little-endian premultiplied BGRA word into straight RGBA for HTML Canvas 2D
// `ImageData` (WHATWG Canvas 2D stores straight sRGB RGBA; `CpuPainter` writes premultiplied sRGB
// BGRA). Fully opaque and fully transparent pixels avoid division (#3026).
function swizzlePremulWord(v) {
    const a = v >>> 24;
    if (a === 255) {
        return (v & 0xff00ff00) | ((v >>> 16) & 0xff) | ((v & 0xff) << 16);
    }
    if (a === 0) {
        return 0;
    }
    const half = a >>> 1;
    let r = ((((v >>> 16) & 0xff) * 255 + half) / a) | 0;
    let g = ((((v >>> 8) & 0xff) * 255 + half) / a) | 0;
    let b = (((v & 0xff) * 255 + half) / a) | 0;
    if (r > 255) r = 255;
    if (g > 255) g = 255;
    if (b > 255) b = 255;
    return r | (g << 8) | (b << 16) | (a << 24);
}

// Swizzles dirty rectangle `[x0, x0 + rw) x [y0, y0 + rh)` from BGRA rows in WASM memory
// (`bgraRows`, covering rows `[y0, y0 + rh)` at `canvasWidth` pixels per row) into a reusable
// JS-heap `ImageData` and uploads only that rectangle in one `putImageData` call.
//
// When `transparent` is true, unpremultiplies translucent pixels (`0 < a < 255`) from
// `CpuPainter`'s premultiplied sRGB BGRA into `ImageData`'s straight sRGB RGBA so the browser does
// not double-premultiply translucent regions when compositing over the page (#3026).
//
// Returns the swizzle duration in milliseconds when `measure` is true, or `0` otherwise.
export function putCpuRect(ctx, imageData, bgraRows, canvasWidth, x0, y0, rw, rh, measure = false, transparent = false) {
    if (!ctx || !imageData || !bgraRows) return 0;
    if (rw <= 0 || rh <= 0 || canvasWidth <= 0) return 0;
    const dst = imageData.data;
    if (!dst || x0 < 0 || y0 < 0 || x0 + rw > imageData.width || y0 + rh > imageData.height) {
        return 0;
    }
    const needBytes = rh * canvasWidth * 4;
    if (bgraRows.byteLength < needBytes) return 0;

    const perf = measure ? globalThis.performance : null;
    const began = perf ? perf.now() : 0;

    const imgW = imageData.width;
    const aligned = LITTLE_ENDIAN && ((bgraRows.byteOffset & 3) === 0) && ((dst.byteOffset & 3) === 0);
    if (aligned) {
        const src32 = new Uint32Array(bgraRows.buffer, bgraRows.byteOffset, needBytes >>> 2);
        const dst32 = new Uint32Array(dst.buffer, dst.byteOffset, dst.byteLength >>> 2);
        if (x0 === 0 && rw === canvasWidth && canvasWidth === imgW) {
            const count = rw * rh;
            const dstBase = y0 * imgW;
            if (transparent) {
                for (let i = 0; i < count; i++) {
                    dst32[dstBase + i] = swizzlePremulWord(src32[i]);
                }
            } else {
                for (let i = 0; i < count; i++) {
                    const v = src32[i];
                    dst32[dstBase + i] = (v & 0xff00ff00) | ((v >>> 16) & 0xff) | ((v & 0xff) << 16);
                }
            }
        } else if (transparent) {
            for (let row = 0; row < rh; row++) {
                let s = row * canvasWidth + x0;
                let d = (y0 + row) * imgW + x0;
                const end = s + rw;
                while (s < end) {
                    dst32[d++] = swizzlePremulWord(src32[s++]);
                }
            }
        } else {
            for (let row = 0; row < rh; row++) {
                let s = row * canvasWidth + x0;
                let d = (y0 + row) * imgW + x0;
                const end = s + rw;
                while (s < end) {
                    const v = src32[s++];
                    dst32[d++] = (v & 0xff00ff00) | ((v >>> 16) & 0xff) | ((v & 0xff) << 16);
                }
            }
        }
    } else if (transparent) {
        for (let row = 0; row < rh; row++) {
            let s = (row * canvasWidth + x0) * 4;
            let d = ((y0 + row) * imgW + x0) * 4;
            const end = s + rw * 4;
            while (s < end) {
                const a = bgraRows[s + 3];
                if (a === 255) {
                    dst[d] = bgraRows[s + 2];
                    dst[d + 1] = bgraRows[s + 1];
                    dst[d + 2] = bgraRows[s];
                    dst[d + 3] = 255;
                } else if (a === 0) {
                    dst[d] = 0;
                    dst[d + 1] = 0;
                    dst[d + 2] = 0;
                    dst[d + 3] = 0;
                } else {
                    const half = a >>> 1;
                    let r = ((bgraRows[s + 2] * 255 + half) / a) | 0;
                    let g = ((bgraRows[s + 1] * 255 + half) / a) | 0;
                    let b = ((bgraRows[s] * 255 + half) / a) | 0;
                    dst[d] = r > 255 ? 255 : r;
                    dst[d + 1] = g > 255 ? 255 : g;
                    dst[d + 2] = b > 255 ? 255 : b;
                    dst[d + 3] = a;
                }
                s += 4;
                d += 4;
            }
        }
    } else {
        for (let row = 0; row < rh; row++) {
            let s = (row * canvasWidth + x0) * 4;
            let d = ((y0 + row) * imgW + x0) * 4;
            const end = s + rw * 4;
            while (s < end) {
                dst[d] = bgraRows[s + 2];
                dst[d + 1] = bgraRows[s + 1];
                dst[d + 2] = bgraRows[s];
                dst[d + 3] = bgraRows[s + 3];
                s += 4;
                d += 4;
            }
        }
    }

    const swizzleMs = perf ? perf.now() - began : 0;
    ctx.putImageData(imageData, 0, 0, x0, y0, rw, rh);
    return swizzleMs;
}

// Shifts scrolled pixels in place on the 2D CPU canvas before uploading only the newly exposed
// dirty tiles (#1631).
export function scrollCpuCanvas(ctx, x, y, w, h, dx, dy) {
    if (!ctx || w <= 0 || h <= 0 || (!dx && !dy)) return;
    const canvas = ctx.canvas;
    if (!canvas) return;
    const sx = Math.max(x, x - dx);
    const sy = Math.max(y, y - dy);
    const ex = Math.min(x + w, x + w - dx);
    const ey = Math.min(y + h, y + h - dy);
    const sw = ex - sx, sh = ey - sy;
    if (sw <= 0 || sh <= 0) return;
    ctx.save();
    ctx.beginPath();
    ctx.rect(x, y, w, h);
    ctx.clip();
    ctx.globalCompositeOperation = 'copy';
    ctx.drawImage(canvas, sx, sy, sw, sh, sx + dx, sy + dy, sw, sh);
    ctx.restore();
}

// Waits for a quiet window (no input/activity for `quietMs`, bounded by `maxWaitMs`) before
// starting synchronous WebGL2 setup on a CPU-first page (#1637).
export function waitForQuiet({ quietMs = 120, maxWaitMs = 600, signal, isBusy } = {}) {
    if (signal?.aborted) return Promise.resolve(false);
    return new Promise(resolve => {
        const started = globalThis.performance?.now?.() ?? Date.now();
        let timer = 0;
        const finish = ok => {
            if (timer) { clearTimeout(timer); timer = 0; }
            signal?.removeEventListener?.('abort', onAbort);
            resolve(ok);
        };
        const onAbort = () => finish(false);
        signal?.addEventListener?.('abort', onAbort, { once: true });
        const check = () => {
            timer = 0;
            if (signal?.aborted) { finish(false); return; }
            const now = globalThis.performance?.now?.() ?? Date.now();
            const elapsed = now - started;
            if (elapsed >= maxWaitMs) { finish(true); return; }
            if (globalThis.navigator?.scheduling?.isInputPending?.({ includeContinuous: true }) || isBusy?.()) {
                timer = setTimeout(check, Math.min(quietMs, Math.max(16, maxWaitMs - elapsed)));
                return;
            }
            finish(true);
        };
        timer = setTimeout(check, quietMs);
    });
}

// A canvas cannot switch context types. Present CPU frames underneath the input canvas
// while its GPU pipelines compile. The owner can style, size and focus the original canvas.
export function mountCPUUnderlay(canvas, transparent = false) {
    const parent = canvas.parentNode;
    if (!parent) return null;
    const doc = canvas.ownerDocument;
    const win = doc.defaultView ?? window;
    const surface = doc.createElement('canvas');
    const context = surface.getContext('2d', {alpha: Boolean(transparent)});
    if (!context) return null;
    context.imageSmoothingEnabled = false;
    surface.setAttribute('data-rune-cpu', '');
    surface.setAttribute('aria-hidden', 'true');
    surface.style.cssText = 'position:fixed;pointer-events:none;display:block;margin:0;border:0;padding:0;';
    const opacity = canvas.style.opacity;
    surface.style.zIndex = getComputedStyle(canvas).zIndex;
    canvas.style.opacity = '0';
    parent.insertBefore(surface, canvas);
    let removed = false;
    function place() {
        const r = canvas.getBoundingClientRect();
        surface.style.left = r.left + 'px';
        surface.style.top = r.top + 'px';
        surface.style.width = r.width + 'px';
        surface.style.height = r.height + 'px';
        if (surface.style.transform !== canvas.style.transform) {
            surface.style.transform = canvas.style.transform;
        }
    }
    place();
    const observer = new ResizeObserver(place);
    observer.observe(canvas);
    win.addEventListener('scroll', place, true);
    win.addEventListener('resize', place);
    win.visualViewport?.addEventListener('resize', place);
    win.visualViewport?.addEventListener('scroll', place);
    return {
        surface, context, place,
        remove() {
            if (removed) return;
            removed = true;
            observer.disconnect();
            win.removeEventListener('scroll', place, true);
            win.removeEventListener('resize', place);
            win.visualViewport?.removeEventListener('resize', place);
            win.visualViewport?.removeEventListener('scroll', place);
            if (canvas.style.opacity === '0') canvas.style.opacity = opacity;
            surface.width = surface.height = 0;
            surface.remove();
        }
    };
}

// Store pixels on the page. Browsers can upload page-owned ImageData without retaining or
// copying an entire WebAssembly memory buffer; only the current strip crosses that boundary.
// Reuses a single canvas-sized ImageData for batched dirty-rect uploads (#2611) and supports
// optional scroll shifts (#1631). Returns whether it presented any pixels.
export function makeCPUFrameTransfer(wasm, transparent = false) {
    let frameImage = null;
    let staged = new Uint8ClampedArray(0);
    const rects = new Uint32Array(8 * 4);
    return (context, address, length) => {
        const info = new DataView(wasm.memory.buffer, address, length);
        const width = info.getUint32(0, true), height = info.getUint32(4, true);
        const count = info.getUint32(8, true), deferred = info.getUint32(12, true);
        const edgesEnd = 32 + 16 * count;
        if (width < 1 || height < 1 || count > 8 || (length !== edgesEnd && length !== edgesEnd + 8)) throw Error('Invalid Rune CPU damage frame');
        const paintUs = info.getFloat64(16, true), rasterUs = info.getFloat64(24, true);
        const fillUs = length === edgesEnd ? 0 : info.getFloat64(edgesEnd, true);
        if (deferred) return false; // A native surface or GPU-only effect keeps the last good frame displayed.
        // Changing a Canvas 2D backing size clears every pixel, including on a deferred resize.
        const resized = context.canvas.width !== width || context.canvas.height !== height;
        if (context.canvas.width !== width) context.canvas.width = width;
        if (context.canvas.height !== height) context.canvas.height = height;
        if (resized || !frameImage || frameImage.width !== width || frameImage.height !== height) {
            frameImage = typeof context.createImageData === 'function'
                ? context.createImageData(width, height)
                : new ImageData(width, height);
        }
        const stats = globalThis.__runeCpuFrames;
        const timed = Array.isArray(stats);
        if (count === 0) {
            if (timed) stats.push([fillUs, paintUs, rasterUs, 0, 0, 0]);
            return false;
        }
        // Optional scroll-shift optimization before dirty-tile upload if exported by reactor;
        // skipped on transparent canvases where self-blitting would composite over prior pixels (#3026).
        if (!transparent && typeof wasm.rune_web_cpu_scroll === 'function') {
            const shiftLen = wasm.rune_web_cpu_scroll();
            if (shiftLen === 24) {
                const shiftView = new DataView(wasm.memory.buffer, wasm.rune_web_buffer(0), 24);
                const sx = shiftView.getInt32(0, true), sy = shiftView.getInt32(4, true);
                const sw = shiftView.getInt32(8, true), sh = shiftView.getInt32(12, true);
                const dx = shiftView.getInt32(16, true), dy = shiftView.getInt32(20, true);
                scrollCpuCanvas(context, sx, sy, sw, sh, dx, dy);
            }
        }
        // The strip export uses the same scratch buffer as this header and can grow WASM memory.
        rects.set(new Uint32Array(wasm.memory.buffer, address + 32, count * 4));
        const started = timed ? performance.now() : 0;
        let swizzleUs = 0, pixels = 0;
        const dst = frameImage?.data;
        for (let r = 0; r < count; ++r) {
            const i = r * 4, x = rects[i], y = rects[i + 1];
            const w = rects[i + 2] - x, h = rects[i + 3] - y;
            if (w <= 0 || h <= 0 || x + w > width || y + h > height) throw Error('Invalid Rune CPU damage rectangle');
            const rowsPerStrip = Math.max(1, Math.floor(16384 / w));
            const copyStart = timed ? performance.now() : 0;
            if (dst) {
                for (let row = 0; row < h; row += rowsPerStrip) {
                    const rows = Math.min(rowsPerStrip, h - row);
                    const n = wasm.rune_web_cpu_rect(r, row, rows);
                    if (n !== rows * w * 4) throw Error('Invalid Rune CPU pixel strip');
                    const pointer = wasm.rune_web_buffer(0);
                    const strip = new Uint8Array(wasm.memory.buffer, pointer, n);
                    if (x === 0 && w === width) {
                        dst.set(strip, (y + row) * width * 4);
                    } else {
                        const rowBytes = w * 4;
                        for (let rr = 0; rr < rows; ++rr) {
                            dst.set(strip.subarray(rr * rowBytes, (rr + 1) * rowBytes), ((y + row + rr) * width + x) * 4);
                        }
                    }
                }
                if (timed) swizzleUs += (performance.now() - copyStart) * 1000;
                context.putImageData(frameImage, 0, 0, x, y, w, h);
            } else {
                const byteCount = w * h * 4;
                if (staged.length < byteCount) staged = new Uint8ClampedArray(byteCount);
                for (let row = 0; row < h; row += rowsPerStrip) {
                    const rows = Math.min(rowsPerStrip, h - row);
                    const n = wasm.rune_web_cpu_rect(r, row, rows);
                    if (n !== rows * w * 4) throw Error('Invalid Rune CPU pixel strip');
                    const pointer = wasm.rune_web_buffer(0);
                    staged.set(new Uint8Array(wasm.memory.buffer, pointer, n), row * w * 4);
                }
                if (timed) swizzleUs += (performance.now() - copyStart) * 1000;
                context.putImageData(new ImageData(staged.subarray(0, byteCount), w, h), x, y);
            }
            pixels += w * h;
        }
        if (timed) stats.push([fillUs, paintUs, rasterUs, (performance.now() - started) * 1000, swizzleUs, pixels]);
        return true;
    };
}
