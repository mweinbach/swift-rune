// Browser rasterization for RuneKit's validated math display lists. Each
// operation carries device pixel coordinates, not a CSS font or raw TeX.
function surface(width, height, doc) {
    const options = {willReadFrequently:true};
    if (typeof OffscreenCanvas === 'function') {
        let canvas;
        try {
            canvas = new OffscreenCanvas(width, height);
            const ctx = canvas.getContext('2d', options);
            if (ctx) return ctx;
        } catch { /* Some engines allow only GPU offscreen contexts. */ }
        if (canvas) canvas.width = canvas.height = 0;
    }
    const canvas = doc?.createElement('canvas');
    if (!canvas) return null;
    canvas.width = width;
    canvas.height = height;
    try {
        const ctx = canvas.getContext('2d', options);
        if (ctx) return ctx;
    } catch { /* Release the backing store immediately. */ }
    canvas.width = canvas.height = 0;
    return null;
}

// Words follow MathRaster.canvasBatches. A batch boundary can only occur
// after a fill or stroke. All contours of a glyph share one nonzero fill.
function draw(ctx, words, style) {
    const floats = new Float32Array(words.buffer, words.byteOffset, words.length);
    let pos = 0, path, subpath = false, mx = 0, my = 0;
    const number = () => {
        const value = floats[pos++];
        if (!Number.isFinite(value)) throw RangeError('Invalid math coordinate');
        return value;
    };
    function color(stroke = false) {
        const rgba = words[pos++];
        if (rgba === undefined) throw RangeError('Missing math color');
        const rgb = rgba & 0xffffff, alpha = rgba >>> 24;
        const field = stroke ? 'strokeStyle' : 'fillStyle';
        if (style[field] !== rgb) {
            ctx[field] = 'rgb(' + (rgb & 255) + ',' + ((rgb >>> 8) & 255) + ',' + (rgb >>> 16) + ')';
            style[field] = rgb;
        }
        if (style.alpha !== alpha) {
            ctx.globalAlpha = alpha / 255;
            style.alpha = alpha;
        }
    }
    while (pos < words.length) {
        const op = words[pos++];
        if (op >= 1 && op <= 5) path ??= new Path2D();
        if (op >= 2 && op <= 4 && !subpath) {
            path.moveTo(mx, my);
            subpath = true;
        }
        switch (op) {
        case 1:
            mx = number(); my = number();
            path.moveTo(mx, my);
            subpath = true;
            break;
        case 2: path.lineTo(number(), number()); break;
        case 3: path.quadraticCurveTo(number(), number(), number(), number()); break;
        case 4: path.bezierCurveTo(number(), number(), number(), number(), number(), number()); break;
        case 5:
            path.closePath();
            subpath = false;
            break;
        case 6:
        case 7:
            if (!path) return false;
            color(op === 7);
            if (op === 6) ctx.fill(path, 'nonzero');
            else ctx.stroke(path);
            path = null;
            subpath = false;
            mx = my = 0;
            break;
        case 8: {
            if (path) return false;
            const x = number(), y = number(), w = number(), h = number();
            color();
            ctx.fillRect(x, y, w, h);
            break;
        }
        default: return false;
        }
    }
    return !path;
}

export function createRuneMathCanvasImports(getMemory, doc = globalThis.document) {
    let ctx, style;
    function release() {
        if (ctx) ctx.canvas.width = ctx.canvas.height = 0;
        ctx = style = null;
    }
    return {
        mathCanvas(phase, width, height, emPx, words, count, output) {
            try {
                switch (phase) {
                case 0:
                    release();
                    if (!(width > 0 && width <= 4096 && height > 0 && height <= 4096) ||
                        width * height > 1048576 || !Number.isFinite(emPx) || emPx <= 0) return 0;
                    ctx = surface(width, height, doc);
                    if (!ctx) return 0;
                    ctx.setTransform(1, 0, 0, 1, 0, 0);
                    ctx.globalAlpha = 1;
                    ctx.clearRect(0, 0, width, height);
                    ctx.lineWidth = Math.max(1, Math.fround(Math.fround(0.04) * emPx));
                    ctx.lineCap = 'butt';
                    ctx.lineJoin = 'miter';
                    ctx.miterLimit = 4;
                    style = {alpha:255};
                    return 1;
                case 1:
                    if (!ctx || count < 0 || count > 1048576) return 0;
                    return draw(ctx, new Uint32Array(getMemory().buffer, words >>> 0, count), style) ? 1 : 0;
                case 2: {
                    if (!ctx) return 0;
                    const w = ctx.canvas.width, h = ctx.canvas.height;
                    const pixels = ctx.getImageData(0, 0, w, h).data;
                    if (pixels.length !== w * h * 4) return 0;
                    new Uint8Array(getMemory().buffer, output >>> 0, pixels.length).set(pixels);
                    return 1;
                }
                case 3:
                    release();
                    return 1;
                }
            } catch {
                release();
            }
            return 0;
        }
    };
}
