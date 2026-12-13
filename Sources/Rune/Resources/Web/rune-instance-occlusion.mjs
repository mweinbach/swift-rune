// Keep the wire stream in painter order. An entry names the later opaque
// instance covering it. Missing maps and UINT32_MAX entries always draw.
export const visibleInstance = 0xffffffff;
const maxCovers = 16, maxGuards = 16, minArea = 4096, continuousK = Math.fround(1.52866483);
const f = Math.fround;
const area = b => f(f(b[2] - b[0]) * f(b[3] - b[1]));
const contains = (a, b) => a[0] <= b[0] && a[1] <= b[1] && a[2] >= b[2] && a[3] >= b[3];
const overlaps = (a, b) => a[0] <= b[2] && a[1] <= b[3] && a[2] >= b[0] && a[3] >= b[1];
const intersection = (a, b) => [Math.max(a[0], b[0]), Math.max(a[1], b[1]), Math.min(a[2], b[2]), Math.min(a[3], b[3])];

function inscribed(box, radii, margin, trim) {
    const limit = f(Math.min(f(box[2] - box[0]), f(box[3] - box[1])) * 0.5);
    const reach = r => r < 0 ? f(Math.min(-r, limit) * continuousK) : Math.min(r, limit);
    const [tl, tr, br, bl] = radii.map(reach);
    return [f(f(box[0] + (trim === 1 ? 0 : Math.max(tl, bl))) + margin),
            f(f(box[1] + (trim === 2 ? 0 : Math.max(tl, tr))) + margin),
            f(f(box[2] - (trim === 1 ? 0 : Math.max(tr, br))) - margin),
            f(f(box[3] - (trim === 2 ? 0 : Math.max(bl, br))) - margin)];
}

function opaqueBox(p, bits, b) {
    if (p[b + 11] !== 1 || p[b + 18] !== 0 || p[b + 2] <= 0 || p[b + 3] <= 0 ||
        p[b + 2] * p[b + 3] < minArea || bits[b + 28] || bits[b + 29] || bits[b + 30] || bits[b + 31]) return;
    for (let j = b; j < b + 28; j++) if (!Number.isFinite(p[j])) return;
    const outer = [p[b], p[b + 1], f(p[b] + p[b + 2]), f(p[b + 1] + p[b + 3])];
    if (outer.some(x => Math.abs(x) > 1e6)) return;
    const [top, right, bottom, left] = p.subarray(b + 20, b + 24);
    const border = p[b + 16], radii = p.subarray(b + 4, b + 8);
    const clip = [f(p[b + 24] + 1), f(p[b + 25] + 1), f(p[b + 26] - 1), f(p[b + 27] - 1)];
    let inner, innerRadii;
    if (top || right || bottom || left) {
        if (border <= 0 || top < 0 || right < 0 || bottom < 0 || left < 0) return;
        inner = [f(outer[0] + left), f(outer[1] + top), f(outer[2] - right), f(outer[3] - bottom)];
        if (inner[0] >= inner[2] || inner[1] >= inner[3]) return;
        const cuts = [Math.max(top,left), Math.max(top,right), Math.max(bottom,right), Math.max(bottom,left)];
        innerRadii = radii.map((r,i) => Math.sign(r) * Math.max(0, Math.abs(r) - cuts[i]));
    }
    const trimmed = trim => {
        let core = inscribed(outer, radii, inner ? 1 : f(1 + Math.max(0, border)), trim);
        if (inner) core = intersection(core, inscribed(inner, innerRadii, 1, trim));
        const r = intersection(core, clip);
        if (r[2] > r[0] && r[3] > r[1] && r[0] - p[b + 24] >= 0.5 && r[1] - p[b + 25] >= 0.5 &&
            p[b + 26] - r[2] >= 0.5 && p[b + 27] - r[3] >= 0.5 && area(r) >= minArea) return r;
    };
    if (!radii.some(Boolean)) return trimmed(0);
    const v = trimmed(1), h = trimmed(2);
    return !v || !h ? v ?? h : area(v) >= area(h) ? v : h;
}

function candidateBounds(p, b, kind) {
    let x = p[b], y = p[b + 1], w = p[b + 2], h = p[b + 3], grow = 1;
    if (w < 0 || h < 0 || !Number.isInteger(kind) || kind < 0 || kind > 11) return;
    for (let i = 0; i < 4; ++i) {
        if (!Number.isFinite(p[b+i]) || !Number.isFinite(p[b+16+i]) || !Number.isFinite(p[b+24+i])) return;
        if ((kind === 0 || kind === 1) && !Number.isFinite(p[b+20+i])) return;
    }
    if (kind === 2) {
        if (p[b + 19] < 0) return;
        const angle = p[b + 16];
        if (angle) {
            const c = Math.abs(f(Math.cos(angle))), s = Math.abs(f(Math.sin(angle)));
            const width = f(f(c * w) + f(s * h)), height = f(f(c * h) + f(s * w));
            x = f(x + f(f(w - width) * 0.5));
            y = f(y + f(f(h - height) * 0.5));
            w = width; h = height;
        } else grow = 0;
    } else if (kind === 1) grow = f(1 + f(3 * p[b + 18]));
    else if (kind === 0 || kind === 4 || kind === 10 || kind === 11) grow = f(1 + f(2 * p[b + 18]));
    if (grow < 0) return;
    const box = [Math.max(f(x - grow), f(p[b + 24] - 1)), Math.max(f(y - grow), f(p[b + 25] - 1)),
                 Math.min(f(f(x + w) + grow), f(p[b + 26] + 1)), Math.min(f(f(y + h) + grow), f(p[b + 27] + 1))];
    if (box.every(Number.isFinite) && box[2] > box[0] && box[3] > box[1]) return box;
}

function blurReach(p, b) {
    const pad = f(f(3 * Math.max(0, p[b + 16])) + 2);
    const x = p[b], y = p[b + 1], x1 = f(x + p[b + 2]), y1 = f(y + p[b + 3]);
    const r = [Math.floor(f(Math.min(x,x1) - pad)) - 1, Math.floor(f(Math.min(y,y1) - pad)) - 1,
               Math.ceil(f(Math.max(x,x1) + pad)) + 1, Math.ceil(f(Math.max(y,y1) + pad)) + 1];
    if (r.every(Number.isFinite)) return r;
}

export function instanceOcclusion(instances, count, fences = []) {
    if (count < 2 || count >= visibleInstance) return null;
    const bits = new Uint32Array(instances.buffer, instances.byteOffset, instances.length);
    const covers = [], guards = [], layers = [];
    let map = null, culled = 0, fence = fences.length;
    const covering = box => covers.find(c => contains(c.box, box) &&
        !guards.some(g => g.index < c.index && overlaps(g.box, box)));
    while (fence > 0 && fences[fence - 1] >= count) fence--;
    for (let i = count - 1; i >= 0; --i) {
        const b = i * 32, kind = instances[b + 17];
        while (fence > 0 && fences[fence - 1] > i) {
            fence--;
            covers.length = guards.length = 0;
        }
        if (kind === 8 || kind === 9 || kind === 12) {
            covers.length = guards.length = 0;
            if (kind === 9) layers.push(i);
            if (kind === 8) {
                const end = layers.pop() ?? count - 1;
                const tag = instances[b + 19];
                if (map && (instances[b + 16] !== 0 || tag === 2 || tag === 4 || tag === 6 || tag === 7)) {
                    for (let j = i; j <= end; ++j) if (map[j] !== visibleInstance) {
                        culled--;
                        map[j] = visibleInstance;
                    }
                }
            }
            continue;
        }
        if (kind === 13) {
            if (!covers.length) continue;
            const box = blurReach(instances, b);
            if (box && !covers.some(c => overlaps(c.box, box))) continue;
            if (box && guards.length < maxGuards) guards.push({index: i, box});
            else covers.length = guards.length = 0;
            continue;
        }
        if (covers.length) {
            const bounds = candidateBounds(instances, b, kind);
            const cover = bounds && covering(bounds);
            if (cover) {
                map ??= new Uint32Array(count).fill(visibleInstance);
                map[i] = cover.index;
                culled++;
            }
        }
        if (kind !== 0) continue;
        const box = opaqueBox(instances, bits, b);
        if (!box) continue;
        let length = 0;
        for (const cover of covers) if (!contains(box, cover.box)) covers[length++] = cover;
        covers.length = length;
        const size = area(box);
        let slot = covers.length;
        if (slot === maxCovers) {
            if (covering(box)) continue;
            slot = 0;
            for (let j = 1; j < covers.length; j++) if (covers[j].size < covers[slot].size) slot = j;
            if (covers[slot].size > size) continue;
        }
        covers[slot] = {index: i, box, size};
        if (slot > 0 && size > covers[0].size) [covers[0], covers[slot]] = [covers[slot], covers[0]];
    }
    return culled ? map : null;
}
