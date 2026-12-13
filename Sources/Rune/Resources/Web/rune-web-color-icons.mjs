// Synchronous counterpart of ColorIconPlan. The browser only sees resolved
// path data. No <img> loads, URL paint servers or DOM insertion are needed.
function context(px, doc) {
    const options = { willReadFrequently: true };
    if (typeof OffscreenCanvas === 'function') {
        try {
            const canvas = new OffscreenCanvas(px, px);
            const ctx = canvas.getContext('2d', options);
            if (ctx) return ctx;
            canvas.width = canvas.height = 0;
        } catch { /* Try a regular canvas. */ }
    }
    const canvas = doc?.createElement?.('canvas');
    if (!canvas) return null;
    canvas.width = canvas.height = px;
    return canvas.getContext('2d', options);
}

function style(ctx, paint) {
    if (paint.color !== undefined) return paint.color;
    const args = paint.gradient;
    const gradient = args.length === 4 ? ctx.createLinearGradient(...args) : ctx.createRadialGradient(...args);
    for (const stop of paint.stops) gradient.addColorStop(stop.offset, stop.color);
    return gradient;
}

function render(ctx, plan) {
    const clips = plan.clips.map(clip => {
        const combined = new Path2D();
        for (const path of clip.paths) combined.addPath(new Path2D(path.d), new DOMMatrix(path.ctm));
        return { path: combined, rule: clip.evenOdd ? 'evenodd' : 'nonzero' };
    });
    for (const op of plan.ops) {
        ctx.save();
        try {
            for (const index of op.clips) ctx.clip(clips[index].path, clips[index].rule);
            const path = new Path2D(op.path.d);
            ctx.setTransform(...op.path.ctm);
            if (op.fill) {
                ctx.fillStyle = style(ctx, op.fill);
                ctx.globalAlpha = op.fill.alpha;
                ctx.fill(path, op.evenOdd ? 'evenodd' : 'nonzero');
            }
            const stroke = op.stroke;
            if (!stroke) continue;
            let edge = path;
            if (stroke.nonScaling) {
                edge = new Path2D();
                edge.addPath(path, new DOMMatrix(op.path.ctm));
                ctx.resetTransform();
            }
            ctx.strokeStyle = style(ctx, stroke.paint);
            ctx.globalAlpha = stroke.paint.alpha;
            ctx.lineWidth = stroke.width;
            ctx.lineCap = stroke.cap;
            ctx.lineJoin = stroke.join;
            ctx.miterLimit = stroke.miter;
            ctx.setLineDash(stroke.dash);
            ctx.lineDashOffset = stroke.offset;
            ctx.stroke(edge);
        } finally {
            ctx.restore();
        }
    }
}

export function createRuneColorIconImports(getMemory, doc = globalThis.document) {
    let ctx;
    const decoder = new TextDecoder('utf-8', { fatal: true });
    return {
        color_icon_rgba(ptr, length, px, output) {
            if (length <= 0 || length > 4 * 1024 * 1024 || px <= 0 || px > 4096) return 0;
            try {
                const buffer = getMemory().buffer;
                const bytes = new Uint8Array(buffer, ptr >>> 0, length);
                const dest = new Uint8Array(buffer, output >>> 0, px * px * 4);
                const plan = JSON.parse(decoder.decode(bytes));
                if (plan.px !== px || !plan.ops.length || plan.ops.length > 1024 || plan.clips.length > 1024) return 0;
                if (!ctx) ctx = context(px, doc);
                if (!ctx) return 0;
                if (ctx.canvas.width !== px) ctx.canvas.width = ctx.canvas.height = px;
                else ctx.clearRect(0, 0, px, px);
                render(ctx, plan);
                dest.set(ctx.getImageData(0, 0, px, px).data);
                return 1;
            } catch {
                return 0;
            } finally {
                // Avoid pinning a large backing store on a one-off request.
                if (ctx && ctx.canvas.width > 1024) {
                    ctx.canvas.width = ctx.canvas.height = 0;
                    ctx = null;
                }
            }
        }
    };
}
