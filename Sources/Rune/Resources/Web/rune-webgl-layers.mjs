// Layer bounds use Rune's top-left device pixels. A turned group is rasterized
// before its rotation, so its target may lie entirely outside the viewport.
const noClip = [-1e6, -1e6, 1e6, 1e6];
const f = Math.fround;

// The wasm32 and browser halves of the host use the same pixel capacity
// regardless of whether isolated groups use SDR or floating-point targets.
export const maxCacheDimension = 3072;
export const maxRetainedTargets = 896;
export const layerBudgetPixels = 28 * 1024 * 1024 / 8;

function intersectsArea(b) {
    return b[2] > b[0] && b[3] > b[1];
}

function intersection(a, b) {
    return [Math.max(a[0], b[0]), Math.max(a[1], b[1]), Math.min(a[2], b[2]), Math.min(a[3], b[3])];
}

function expanded(b, amount) {
    return [f(b[0] - amount), f(b[1] - amount), f(b[2] + amount), f(b[3] + amount)];
}

function snapped(b) {
    return [Math.floor(b[0]), Math.floor(b[1]), Math.ceil(b[2]), Math.ceil(b[3])];
}

function include(edges, left, top, right, bottom) {
    if (right <= left || bottom <= top) return;
    if (intersectsArea(edges)) {
        edges[0] = Math.min(edges[0], left);
        edges[1] = Math.min(edges[1], top);
        edges[2] = Math.max(edges[2], right);
        edges[3] = Math.max(edges[3], bottom);
    } else {
        edges[0] = left;
        edges[1] = top;
        edges[2] = right;
        edges[3] = bottom;
    }
}

function turned(b, angle, pivotX, pivotY) {
    if (!angle || !intersectsArea(b)) return b;
    const c = f(Math.cos(angle)), s = f(Math.sin(angle));
    const out = [Infinity, Infinity, -Infinity, -Infinity];
    for (let i = 0; i < 4; ++i) {
        const dx = f(b[(i & 1) * 2] - pivotX), dy = f(b[(i & 2) + 1] - pivotY);
        const x = f(f(pivotX + f(c * dx)) - f(s * dy));
        const y = f(f(pivotY + f(s * dx)) + f(c * dy));
        out[0] = Math.min(out[0], x);
        out[1] = Math.min(out[1], y);
        out[2] = Math.max(out[2], x);
        out[3] = Math.max(out[3], y);
    }
    return out;
}

// Matrix slots in the shared 128-byte instance ABI. Work in double until
// uploading the inverse to avoid cancellation near a translated pivot.
export function layerMatrix(p, base = 0) {
    const tag = p[base + 19];
    if (tag !== 3 && tag !== 5) return null;
    const a = p[base + 12], b = p[base + 13], c = p[base + 20];
    const d = p[base + 14], e = p[base + 15], f = p[base + 21];
    const g = tag === 5 ? p[base + 8] : 0;
    const h = tag === 5 ? p[base + 9] : 0;
    const i = tag === 5 ? p[base + 10] : 1;
    const forward = [a, b, c, d, e, f, g, h, i];
    const cofactors = [e*i - f*h, c*h - b*i, b*f - c*e,
        f*g - d*i, a*i - c*g, c*d - a*f,
        d*h - e*g, b*g - a*h, a*e - b*d];
    const A = a * cofactors[0], B = b * cofactors[3], C = c * cofactors[6];
    const determinant = A + B + C;
    const scale = tag === 3 ? a*a + b*b + d*d + e*e : Math.abs(A) + Math.abs(B) + Math.abs(C);
    let inverse = null;
    if (Number.isFinite(determinant) && Math.abs(determinant) > 1e-12 * Math.max(1, scale)) {
        const rows = cofactors.map(value => value / determinant);
        if (rows.every(value => Number.isFinite(Math.fround(value)))) inverse = rows;
    }
    return { forward, inverse };
}

export function inverseRows(matrix) {
    const inv = matrix?.inverse;
    if (!inv) return [0, 0, 0, matrix ? -1 : 0, 0, 0, 0, 0, 0, 0, 0, 0];
    return [inv[0], inv[1], inv[2], 1, inv[3], inv[4], inv[5], 0, inv[6], inv[7], inv[8], 0];
}

// Clip against w before dividing. A horizon crossing can expose a visible
// strip even when projecting just the four corners misses the viewport.
export function projectedBounds(edges, rows) {
    if (!rows || !intersectsArea(edges)) return [0, 0, 0, 0];
    const out = [Infinity, Infinity, -Infinity, -Infinity];
    const near = 1e-6, limit = 1e7;
    function add(x, y, w) {
        x = Math.max(-limit, Math.min(limit, x / w));
        y = Math.max(-limit, Math.min(limit, y / w));
        out[0] = Math.min(out[0], x);
        out[1] = Math.min(out[1], y);
        out[2] = Math.max(out[2], x);
        out[3] = Math.max(out[3], y);
    }
    let px, py, pw;
    for (const [xi, yi] of [[0, 1], [2, 1], [2, 3], [0, 3], [0, 1]]) {
        const x = edges[xi], y = edges[yi];
        const qx = x*rows[0] + y*rows[1] + rows[2];
        const qy = x*rows[3] + y*rows[4] + rows[5];
        const qw = x*rows[6] + y*rows[7] + rows[8];
        if (qw >= near) add(qx, qy, qw);
        if (pw !== undefined && (pw >= near) !== (qw >= near)) {
            const t = (near - pw) / (qw - pw);
            add(px + (qx - px) * t, py + (qy - py) * t, near);
        }
        px = qx; py = qy; pw = qw;
    }
    return intersectsArea(out) ? out.map(f) : [0, 0, 0, 0];
}

export function layerBlendMode(marker, additive) {
    const mode = (marker[16] >>> 1) & 0x7f;
    return mode >= 1 && mode <= 11 ? mode : additive ? 1 : 0;
}

export function webGLBlend(gl, mode) {
    let src = gl.ONE, dst = gl.ONE_MINUS_SRC_ALPHA, srcA = src, dstA = dst, op = gl.FUNC_ADD;
    switch (mode) {
        case 1: dst = dstA = gl.ONE; break;
        case 2: src = gl.DST_COLOR; break;
        case 3: dst = gl.ONE_MINUS_SRC_COLOR; break;
        case 4: op = gl.MIN; break;
        case 5: op = gl.MAX; break;
        case 6: src = srcA = gl.ONE_MINUS_DST_ALPHA; dst = dstA = gl.ONE; break;
        case 7: src = gl.DST_ALPHA; srcA = gl.ZERO; dstA = gl.ONE; break;
        case 8: src = srcA = gl.ZERO; break;
        case 9: src = srcA = gl.ONE_MINUS_DST_ALPHA; break;
        case 10: src = srcA = gl.DST_ALPHA; dst = dstA = gl.ZERO; break;
        case 11: src = srcA = gl.ZERO; dst = dstA = gl.SRC_ALPHA; break;
    }
    gl.blendEquationSeparate(op, gl.FUNC_ADD);
    gl.blendFuncSeparate(src, dst, srcA, dstA);
}

export function webGPUBlend(mode) {
    const color = { srcFactor: 'one', dstFactor: 'one-minus-src-alpha' };
    const alpha = { ...color };
    switch (mode) {
        case 1: color.dstFactor = alpha.dstFactor = 'one'; break;
        case 2: color.srcFactor = 'dst'; break;
        case 3: color.dstFactor = 'one-minus-src'; break;
        case 4: case 5:
            color.operation = mode === 4 ? 'min' : 'max';
            color.dstFactor = 'one';
            break;
        case 6:
            color.srcFactor = alpha.srcFactor = 'one-minus-dst-alpha';
            color.dstFactor = alpha.dstFactor = 'one';
            break;
        case 7: color.srcFactor = 'dst-alpha'; alpha.srcFactor = 'zero'; alpha.dstFactor = 'one'; break;
        case 8: color.srcFactor = alpha.srcFactor = 'zero'; break;
        case 9: color.srcFactor = alpha.srcFactor = 'one-minus-dst-alpha'; break;
        case 10:
            color.srcFactor = alpha.srcFactor = 'dst-alpha';
            color.dstFactor = alpha.dstFactor = 'zero';
            break;
        case 11:
            color.srcFactor = alpha.srcFactor = 'zero';
            color.dstFactor = alpha.dstFactor = 'src-alpha';
            break;
    }
    return { color, alpha };
}

function halo(bounds, reach, inverse) {
    if (!reach) return bounds;
    const [l, t, r, b] = reach;
    return inverse ? [bounds[0] - r, bounds[1] - b, bounds[2] + l, bounds[3] + t]
                   : [bounds[0] - l, bounds[1] - t, bounds[2] + r, bounds[3] + b];
}

function beginScope(p, base, index, parent, viewport, filter) {
    const x = p[base], y = p[base + 1];
    const clip = p.subarray(base + 24, base + 28);
    const sigma = Math.min(64, p[base + 18]);
    const grow = sigma >= 0.05 ? Math.ceil(f(3 * sigma)) : 0;
    const smear = filter?.tag === 6 ? Math.min(64, Math.max(0, filter.values[8], filter.values[9])) : 0;
    const matrix = layerMatrix(p, base);
    const angle = matrix ? 0 : p[base + 13], pivotX = p[base + 14], pivotY = p[base + 15];
    const free = !!matrix || angle !== 0 || !!parent?.free;
    let frame;
    if (free) {
        const outer = parent?.free ? parent.frame : expanded(viewport, parent?.support ?? 0);
        const shown = intersection(outer, clip);
        frame = matrix ? projectedBounds(shown, matrix.inverse) : turned(shown, -angle, pivotX, pivotY);
    }
    const limit = parent && !parent.free ?
        halo(expanded(intersection(parent.clip, parent.limit), parent.grow), parent.reach, true) : noClip;
    const reach = filter?.tag === 8 ? Array.from(filter.values.subarray(0, 4), Math.ceil) : null;
    return {
        index, parent, clip, grow, angle, pivotX, pivotY, free, frame, limit, matrix,
        support: (parent?.support ?? 0) + grow + smear + (reach ? Math.max(...reach) : 0), smear, reach,
        cached: p[base + 19] >= 0.5 && p[base + 19] < 1.5, // 2 = El.shader layer
        hidden: p[base + 11] <= 0 || (!!matrix && !matrix.inverse),
        edges: [x, y, f(x + p[base + 2]), f(y + p[base + 3])],
    };
}

function includeInstance(scope, p, base, kind) {
    let x = p[base], y = p[base + 1], w = p[base + 2], h = p[base + 3];
    const soft = p[base + 18];
    let grow = 1;
    if (kind === 2) {
        const angle = p[base + 16];
        if (angle !== 0) {
            const c = Math.abs(f(Math.cos(angle))), s = Math.abs(f(Math.sin(angle)));
            const width = f(f(c * w) + f(s * h)), height = f(f(s * w) + f(c * h));
            x = f(x + f(f(w - width) * 0.5));
            y = f(y + f(f(h - height) * 0.5));
            w = width;
            h = height;
        }
        grow = 0;
    } else if (kind === 1) {
        grow = f(f(3 * soft) + 1);
    } else if (kind === 12) {
        grow = f(soft + 1);
    } else if (kind === 0 || kind === 4 || kind === 10 || kind === 11) {
        grow = f(1 + f(2 * soft));
    }
    include(scope.edges, Math.max(f(x - grow), p[base + 24]), Math.max(f(y - grow), p[base + 25]),
        Math.min(f(f(x + w) + grow), p[base + 26]), Math.min(f(f(y + h) + grow), p[base + 27]));
}

export function primitiveBounds(instances, index) {
    const scope = {edges: [0, 0, 0, 0]};
    includeInstance(scope, instances, index * 32, instances[index * 32 + 17]);
    return scope.edges;
}

function finishScope(scope, viewport) {
    const clip = scope.free ? scope.frame : intersection(scope.clip, scope.limit);
    let visible = expanded(intersection(scope.edges, halo(expanded(clip, scope.smear), scope.reach, true)), scope.grow);
    if (!scope.free) visible = intersection(visible, expanded(viewport, scope.support));
    scope.visible = snapped(visible);
    scope.edges = scope.cached ? snapped(scope.edges) : scope.visible;
    if (scope.parent && !scope.parent.cached) {
        const bounds = scope.matrix ? projectedBounds(scope.edges, scope.matrix.forward)
            : turned(scope.edges, scope.angle, scope.pivotX, scope.pivotY);
        include(scope.parent.edges, ...halo(expanded(bounds, scope.smear), scope.reach, false));
    }
}

// The capture uses edge coordinates. The intermediate target uses an origin and size.
export function scrollStripRects(filter) {
    const f = filter?.values;
    if (filter?.tag !== 7 || !f || !Number.isInteger(f[28]) || f[28] < 1 || f[28] > 4) return null;
    const cap = f.slice(24, 28);
    const tmp = f.slice(20, 24);
    for (let axis = 0; axis < 2; ++axis) {
        if (!(cap[axis] <= tmp[axis] && tmp[axis] < tmp[axis + 2] && tmp[axis + 2] <= cap[axis + 2])) return null;
        if (cap[axis + 2] - cap[axis] > 65536 ||
            !Number.isInteger(cap[axis]) || !Number.isInteger(cap[axis + 2]) ||
            !Number.isInteger(tmp[axis]) || !Number.isInteger(tmp[axis + 2])) return null;
    }
    return { cap, temp: [tmp[0], tmp[1], tmp[2] - tmp[0], tmp[3] - tmp[1]] };
}

// The returned rect is [left, top, width, height] in the group's working space.
export function planLayerRects(instances, width, height, surfaces = [], filters) {
    const viewport = [0, 0, width, height];
    const scopes = [], stack = [];
    let surface = 0;
    for (let base = 0, i = 0; base < instances.length; base += 32, ++i) {
        const parent = stack.at(-1);
        while (surface < surfaces.length && surfaces[surface].before <= i) {
            const u = surfaces[surface++].uniforms;
            if (parent && !parent.cached) {
                include(parent.edges, Math.max(u[4], u[16]), Math.max(u[5], u[17]),
                    Math.min(f(u[4] + u[6]), u[18]), Math.min(f(u[5] + u[7]), u[19]));
            }
        }
        const kind = Math.round(instances[base + 17]);
        if (kind === 8) {
            const scope = beginScope(instances, base, i, parent, viewport, filters?.get(i));
            scopes.push(scope);
            stack.push(scope);
        } else if (kind === 9) {
            if (!parent) throw new Error('Unexpected Rune GL layer end');
            finishScope(stack.pop(), viewport);
        } else if (parent && !parent.cached) {
            includeInstance(parent, instances, base, kind);
        }
    }
    if (stack.length) throw new Error('Unclosed Rune GL layer');

    let cachePixels = 0, cacheCount = 0;
    const rects = new Map();
    for (const scope of scopes) {
        scope.hidden ||= !!scope.parent?.hidden || !intersectsArea(scope.visible) || !intersectsArea(scope.edges);
        if (scope.hidden) {
            rects.set(scope.index, [0, 0, 0, 0]);
            continue;
        }
        let bounds = scope.edges;
        const strip = scrollStripRects(filters?.get(scope.index));
        if (strip) {
            bounds = intersection(bounds, strip.cap);
            if (!intersectsArea(bounds)) {
                rects.set(scope.index, [0, 0, 0, 0]);
                continue;
            }
        }
        if (scope.cached) {
            // Both browser backends capture exact extents. Charge those
            // texels here too, so a 1290×2796 mobile layer stays resident.
            const w = bounds[2] - bounds[0];
            const h = bounds[3] - bounds[1];
            const pixels = w * h;
            if (w <= maxCacheDimension && h <= maxCacheDimension &&
                cacheCount < maxRetainedTargets && cachePixels + pixels <= layerBudgetPixels) {
                cachePixels += pixels;
                ++cacheCount;
            } else {
                bounds = scope.visible;
            }
        }
        rects.set(scope.index, [bounds[0], bounds[1], bounds[2] - bounds[0], bounds[3] - bounds[1]]);
    }
    return rects;
}
