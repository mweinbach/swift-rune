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
// (`bgraRows`, covering rows `[y0, y0 + rh)` at `canvasWidth` pixels per row) into a bounded
// reusable JS-heap `ImageData` strip (`w x stripH`, `stripH <= 256`) and uploads horizontal slices
// via `putImageData(imageData, 0, y0 + rowOff, x0, 0, rw, chunkH)`.
//
// When `transparent` is true, unpremultiplies translucent pixels (`0 < a < 255`) from
// `CpuPainter`'s premultiplied sRGB BGRA into `ImageData`'s straight sRGB RGBA so the browser does
// not double-premultiply translucent regions when compositing over the page.
//
// Returns the total swizzle duration in milliseconds when `measure` is true, or `0` otherwise.
export function putCpuRect(ctx, imageData, bgraRows, canvasWidth, x0, y0, rw, rh, measure = false, transparent = false) {
    if (!ctx || !imageData || !bgraRows) return 0;
    if (rw <= 0 || rh <= 0 || canvasWidth <= 0) return 0;
    const dst = imageData.data;
    const imgW = imageData.width;
    const stripH = imageData.height;
    if (!dst || imgW <= 0 || stripH <= 0 || x0 < 0 || y0 < 0 || x0 + rw > imgW || x0 + rw > canvasWidth) {
        return 0;
    }
    const needBytes = rh * canvasWidth * 4;
    if (bgraRows.byteLength < needBytes) return 0;

    const perf = measure ? globalThis.performance : null;
    const aligned = LITTLE_ENDIAN && ((bgraRows.byteOffset & 3) === 0) && ((dst.byteOffset & 3) === 0);
    const src32 = aligned ? new Uint32Array(bgraRows.buffer, bgraRows.byteOffset, needBytes >>> 2) : null;
    const dst32 = aligned ? new Uint32Array(dst.buffer, dst.byteOffset, dst.byteLength >>> 2) : null;
    const fullRow = x0 === 0 && rw === canvasWidth && canvasWidth === imgW;

    let swizzleMs = 0;
    for (let rowOff = 0; rowOff < rh; rowOff += stripH) {
        const chunkH = Math.min(stripH, rh - rowOff);
        const dstY = y0 + rowOff;
        const began = perf ? perf.now() : 0;

        if (aligned) {
            if (fullRow) {
                const srcBase = rowOff * canvasWidth;
                const count = rw * chunkH;
                if (transparent) {
                    for (let i = 0; i < count; i++) {
                        dst32[i] = swizzlePremulWord(src32[srcBase + i]);
                    }
                } else {
                    for (let i = 0; i < count; i++) {
                        const v = src32[srcBase + i];
                        dst32[i] = (v & 0xff00ff00) | ((v >>> 16) & 0xff) | ((v & 0xff) << 16);
                    }
                }
            } else if (transparent) {
                for (let row = 0; row < chunkH; row++) {
                    let s = (rowOff + row) * canvasWidth + x0;
                    let d = row * imgW + x0;
                    const end = s + rw;
                    while (s < end) {
                        dst32[d++] = swizzlePremulWord(src32[s++]);
                    }
                }
            } else {
                for (let row = 0; row < chunkH; row++) {
                    let s = (rowOff + row) * canvasWidth + x0;
                    let d = row * imgW + x0;
                    const end = s + rw;
                    while (s < end) {
                        const v = src32[s++];
                        dst32[d++] = (v & 0xff00ff00) | ((v >>> 16) & 0xff) | ((v & 0xff) << 16);
                    }
                }
            }
        } else if (transparent) {
            for (let row = 0; row < chunkH; row++) {
                let s = ((rowOff + row) * canvasWidth + x0) * 4;
                let d = (row * imgW + x0) * 4;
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
            for (let row = 0; row < chunkH; row++) {
                let s = ((rowOff + row) * canvasWidth + x0) * 4;
                let d = (row * imgW + x0) * 4;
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

        if (perf) swizzleMs += perf.now() - began;
        ctx.putImageData(imageData, 0, dstY, x0, 0, rw, chunkH);
    }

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

// Drive the same per-window reducer used by Swift's portable host tests.
// Every scheduled check gets a distinct token so an old callback cannot
// accidentally consume the latest Swift attempt after an urgent redraw.
export function startCPUFirstGPU({
    step, webgpu, webgl, allowWebGL, canFallback, signal,
    clock = () => performance.now(), schedule = setTimeout, cancel = clearTimeout,
    asyncPipelines = typeof globalThis.navigator?.gpu?.requestAdapter === 'function' &&
        typeof globalThis.GPUDevice?.prototype?.createRenderPipelineAsync === 'function'
}) {
    const capabilities = (webgpu ? 1 : 0) | (asyncPipelines ? 2 : 0) | (allowWebGL ? 4 : 0);
    let first = true, done = false, timer, resolve, reject, probeError;
    const ready = new Promise((ok, fail) => { resolve = ok; reject = fail; });
    const stop = () => finish();
    function finish(error) {
        if (done) return;
        done = true;
        signal?.removeEventListener('abort', stop);
        if (timer) cancel(timer.id);
        timer = null;
        if (error) reject(error);
        else resolve();
    }
    function send(event) {
        if (done) return;
        try {
            const action = step(event, capabilities, clock());
            if (action >= 0) {
                if (timer) cancel(timer.id);
                const token = timer = {};
                token.id = schedule(() => {
                    if (token !== timer) return;
                    timer = null;
                    send(3); // CheckDue
                }, Math.ceil(action));
            } else if (action === -2) {
                Promise.resolve(webgpu()).then(() => {
                    send(4); // WebGPUSucceeded
                    finish();
                }, error => {
                    if (done) return;
                    if (canFallback && !canFallback(error)) { finish(error); return; }
                    probeError = error;
                    send(5); // WebGPUFailed always yields, even when quiet or urgent.
                });
            } else if (action === -3) {
                Promise.resolve(webgl()).then(() => finish(), finish);
            } else if (action === -4) {
                finish(probeError ?? Error('No GPU backend available for Rune'));
            }
        } catch (error) { finish(error); }
    }
    if (signal?.aborted) stop();
    else signal?.addEventListener('abort', stop, { once: true });
    return {
        ready,
        frame(blocked) {
            send(blocked ? 1 : first ? 0 : 2); // NeedsGPU, FirstPresented or FrameDrawn
            first = false;
        }
    };
}

// Older reactors do not export rune_web_gpu_startup.
// Waits for a quiet window (no input/activity for `quietMs`, bounded by `maxWaitMs`) before
// starting synchronous WebGL2 setup on a CPU-first page (#1637).
export function waitForQuiet({ quietMs = 250, maxWaitMs = 3000, signal, isBusy } = {}) {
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

// The copy and its smaller upload set form one transaction. Keep the
// original rectangles until drawImage succeeds. A page can then recover
// the frame from the unshifted damage set if a canvas rejects a copy.
function tryCPUBlit(context, wasm, width, height, rects) {
    if (typeof context.drawImage !== 'function') return -1;
    const bytes = wasm.rune_web_cpu_blit();
    if (bytes < 28 || bytes > 28 + 16 * 8 || (bytes - 28) % 16) return -1;
    const address = wasm.rune_web_buffer(0);
    if (address < 0 || address % 4 || address + bytes > wasm.memory.buffer.byteLength) return -1;
    const plan = new Uint32Array(wasm.memory.buffer, address, bytes / 4);
    const [sx, sy, dx, dy, w, h, count] = plan;
    if (bytes !== 28 + 16 * count || !w || !h || sx + w > width || sy + h > height ||
        dx + w > width || dy + h > height) return -1;
    for (let i = 7; i < plan.length; i += 4) {
        if (plan[i] >= plan[i + 2] || plan[i + 1] >= plan[i + 3] ||
            plan[i + 2] > width || plan[i + 3] > height) return -1;
    }
    try {
        context.drawImage(context.canvas, sx, sy, w, h, dx, dy, w, h);
    } catch {
        return -1;
    }
    rects.set(plan.subarray(7));
    return count;
}

// Store pixels on the page. Browsers can upload page-owned ImageData without retaining or
// copying an entire WebAssembly memory buffer; only the current strip crosses that boundary.
// The WASI guest returns straight RGBA in small reads. Group those reads into
// bounded page-owned strips and reuse one allocation across frames.
export function makeCPUFrameTransfer(wasm, transparent = false) {
    let frameImage = null;
    const rects = new Uint32Array(8 * 4);
    return (context, address, length) => {
        const info = new DataView(wasm.memory.buffer, address, length);
        const width = info.getUint32(0, true), height = info.getUint32(4, true);
        let count = info.getUint32(8, true), base = 0;
        const deferred = info.getUint32(12, true);
        const edgesEnd = 32 + 16 * count;
        if (width < 1 || height < 1 || count > 8 || (length !== edgesEnd && length !== edgesEnd + 8)) throw Error('Invalid Rune CPU damage frame');
        const paintUs = info.getFloat64(16, true), rasterUs = info.getFloat64(24, true);
        const fillUs = length === edgesEnd ? 0 : info.getFloat64(edgesEnd, true);
        if (deferred) return false; // A native surface or GPU-only effect keeps the last good frame displayed.
        // Changing a Canvas 2D backing size clears every pixel, including on a deferred resize.
        const resized = context.canvas.width !== width || context.canvas.height !== height;
        if (context.canvas.width !== width) context.canvas.width = width;
        if (context.canvas.height !== height) context.canvas.height = height;
        const stripHeight = Math.min(height, 256);
        if (!frameImage || frameImage.width !== width || frameImage.height !== stripHeight) {
            frameImage = typeof context.createImageData === 'function'
                ? context.createImageData(width, stripHeight)
                : new ImageData(width, stripHeight);
        }
        const stats = globalThis.__runeCpuFrames;
        const timed = Array.isArray(stats);
        if (count === 0) {
            if (timed) stats.push([fillUs, paintUs, rasterUs, 0, 0, 0]);
            return false;
        }
        // All subsequent exports can replace this scratch buffer or grow WASM memory.
        rects.set(new Uint32Array(wasm.memory.buffer, address + 32, count * 4));
        const started = timed ? performance.now() : 0;
        // Optional scroll-shift optimization before dirty-tile upload if exported by reactor;
        // skipped on transparent canvases where self-blitting would composite over prior pixels (#3026).
        if (!transparent && !resized && typeof wasm.rune_web_cpu_blit === 'function') {
            const shifted = tryCPUBlit(context, wasm, width, height, rects);
            if (shifted >= 0) {
                base = 8;
                count = shifted;
            }
        } else if (!transparent && !resized && typeof wasm.rune_web_cpu_scroll === 'function') {
            const shiftLen = wasm.rune_web_cpu_scroll();
            if (shiftLen === 24) {
                const shiftView = new DataView(wasm.memory.buffer, wasm.rune_web_buffer(0), 24);
                const sx = shiftView.getInt32(0, true), sy = shiftView.getInt32(4, true);
                const sw = shiftView.getInt32(8, true), sh = shiftView.getInt32(12, true);
                const dx = shiftView.getInt32(16, true), dy = shiftView.getInt32(20, true);
                scrollCpuCanvas(context, sx, sy, sw, sh, dx, dy);
            }
        }
        let swizzleUs = 0, pixels = 0;
        const dst = frameImage.data;
        for (let r = 0; r < count; ++r) {
            const i = r * 4, x = rects[i], y = rects[i + 1];
            const w = rects[i + 2] - x, h = rects[i + 3] - y;
            if (w <= 0 || h <= 0 || x + w > width || y + h > height) throw Error('Invalid Rune CPU damage rectangle');
            const rowsPerRead = Math.max(1, Math.floor(16384 / w));
            const rowBytes = w * 4;
            for (let start = 0; start < h; start += stripHeight) {
                const chunk = Math.min(stripHeight, h - start);
                const copyStart = timed ? performance.now() : 0;
                for (let row = 0; row < chunk; row += rowsPerRead) {
                    const rows = Math.min(rowsPerRead, chunk - row);
                    const n = wasm.rune_web_cpu_rect(base + r, start + row, rows);
                    if (n !== rows * rowBytes) throw Error('Invalid Rune CPU pixel strip');
                    const pointer = wasm.rune_web_buffer(0);
                    const strip = new Uint8Array(wasm.memory.buffer, pointer, n);
                    if (x === 0 && w === width) {
                        dst.set(strip, row * rowBytes);
                    } else {
                        for (let rr = 0; rr < rows; ++rr) {
                            dst.set(strip.subarray(rr * rowBytes, (rr + 1) * rowBytes), ((row + rr) * width + x) * 4);
                        }
                    }
                }
                if (timed) swizzleUs += (performance.now() - copyStart) * 1000;
                context.putImageData(frameImage, 0, y + start, x, 0, w, chunk);
            }
            pixels += w * h;
        }
        if (timed) stats.push([fillUs, paintUs, rasterUs, (performance.now() - started) * 1000, swizzleUs, pixels]);
        return true;
    };
}
