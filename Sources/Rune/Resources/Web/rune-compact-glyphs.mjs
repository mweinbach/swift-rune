// The packet and the CPU diff baseline remain wide. Only root-level runs of
// ordinary gray glyphs can omit the other fields of the 128-byte instance.
const words = 32, minRun = 8, styleCount = 64, styleWords = 16, vertexWords = 6;
export const compactStride = vertexWords * 4;
export const compactStyleBlockBytes = styleCount * styleWords * 4;

function eligible(a, bits, i, page) {
    if (a[i+17] !== 2 || a[i+18] !== page || a[i+16] !== 0 || !(a[i+19] >= 0) ||
        a[i+22] !== 0 || a[i+23] !== 0) return false;
    if (!Number.isInteger(a[i+20]) || !Number.isInteger(a[i+21]) ||
        a[i+20] < 0 || a[i+20] >= 2048 || a[i+21] < 0 || a[i+21] >= 2048 || !Number.isFinite(a[i+19])) return false;
    for (let n = 0; n < 4; n++) {
        if (a[i+4+n] !== 0 || a[i+12+n] !== 0 ||
            !Number.isFinite(a[i+n]) || !Number.isFinite(a[i+8+n]) || !Number.isFinite(a[i+24+n])) return false;
    }
    return true;
}

function grow(array, required, minimum) {
    if (array.length >= required) return array;
    const next = new Uint32Array(Math.max(minimum, 2 ** Math.ceil(Math.log2(required))));
    next.set(array);
    return next;
}

export class CompactGlyphPlan {
    constructor() {
        this.runs = [];
        this.glyphs = new Uint32Array(0);
        this.styles = new Uint32Array(0);
        this.clear();
    }

    clear() {
        this.glyphCount = 0;
        this.styleCount = 0;
        this.blocks = 0;
        this.runs.length = 0;
    }

    discardShadow() {
        this.glyphs = new Uint32Array(0);
        this.styles = new Uint32Array(0);
    }

    // Compare the wire bits, including signed zero, before sharing an entry.
    style(bits, i, base) {
        const styles = this.styles;
        for (let n = this.styleCount - 1; n >= base; n--) {
            const index = n * styleWords;
            if (styles[index+12] !== bits[i+19]) continue;
            let k = 0;
            while (k < 4 && styles[index+k] === bits[i+8+k] &&
                styles[index+k+4] === bits[i+24+k] && styles[index+k+8] === bits[i+28+k]) k++;
            if (k === 4) return n - base;
        }
        if (this.styleCount === base + styleCount) return -1;
        const slot = this.styleCount++, index = slot * styleWords;
        for (let k = 0; k < 4; k++) {
            styles[index+k] = bits[i+8+k];
            styles[index+k+4] = bits[i+24+k];
            styles[index+k+8] = bits[i+28+k];
        }
        styles[index+12] = bits[i+19];
        return slot - base;
    }

    pack(a, count) {
        this.clear();
        if (count < minRun) return;
        const bits = new Uint32Array(a.buffer, a.byteOffset, count * words);
        let depth = 0;
        for (let start = 0; start < count;) {
            const i = start * words, kind = a[i+17];
            if (kind === 8) depth++;
            if (kind === 9 && depth > 0) depth--;
            const page = a[i+18];
            if (kind !== 2 || depth || !Number.isInteger(page) || page < 0 || page > 0xffffffff ||
                !eligible(a, bits, i, page)) {
                start++;
                continue;
            }
            let end = start + 1;
            while (end < count && eligible(a, bits, end * words, page)) end++;
            if (end - start >= minRun) {
                this.glyphs = grow(this.glyphs, (this.glyphCount + end - start) * vertexWords, 256 * vertexWords);
                this.packRun(a, bits, start, end, page);
            }
            start = end;
        }
    }

    packRun(a, bits, start, end, page) {
        if (!this.blocks) this.blocks = 1;
        while (end - start >= minRun) {
            const block = this.blocks - 1, base = block * styleCount;
            const first = this.glyphCount, initial = this.styleCount;
            this.styles = grow(this.styles, this.blocks * styleCount * styleWords, 0);
            let next = start;
            for (; next < end; next++) {
                const i = next * words, style = this.style(bits, i, base);
                if (style < 0) break;
                const v = this.glyphCount++ * vertexWords;
                for (let n = 0; n < 4; n++) this.glyphs[v+n] = bits[i+n];
                this.glyphs[v+4] = a[i+20] | (a[i+21] << 16);
                this.glyphs[v+5] = style;
            }
            if (next - start >= minRun) {
                this.runs.push({start, end: next, first, block, page});
                start = next;
            } else {
                // Retry the whole run instead of stranding a short prefix in
                // the final few styles of a nearly full block.
                this.styleCount = initial;
                this.glyphCount = first;
            }
            if (end - start < minRun) break;
            const blockEnd = this.blocks * styleCount;
            this.styles.fill(0, this.styleCount * styleWords, blockEnd * styleWords);
            this.styleCount = blockEnd;
            this.blocks++;
        }
    }

    // One tight changed vertex hull and one changed style hull per block.
    sync(previous, write) {
        delta(this.glyphs, previous?.glyphs, previous?.glyphCount, 0, this.glyphCount, vertexWords, write, false);
        for (let n = 0; n < this.styleCount; n += styleCount) {
            delta(this.styles, previous?.styles, previous?.styleCount, n,
                Math.min(this.styleCount, n + styleCount), styleWords, write, true);
        }
    }
}

function delta(next, previous, previousCount, start, end, stride, write, style) {
    let lo = start * stride, hi = end * stride;
    if (previous?.length) {
        const common = Math.min(previousCount * stride, hi);
        while (lo < common && next[lo] === previous[lo]) lo++;
        if (hi <= common) while (hi > lo && next[hi-1] === previous[hi-1]) hi--;
    }
    if (hi <= lo) return;
    lo = Math.floor(lo/stride) * stride;
    hi = Math.ceil(hi/stride) * stride;
    write(style, next, lo, hi-lo);
}

function firstRun(runs, start) {
    let lo = 0, hi = runs.length;
    while (lo < hi) {
        const mid = Math.floor((lo + hi) / 2);
        if (runs[mid].end <= start) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}

// The ordinary buffer skipped these slots last frame. Repair exactly those that
// have become wide again even if their logical packet bytes have not changed.
export function wideWrites(dirty, previous, runs, count, write, coalesce = false) {
    let old = 0, change = 0, next = 0, lo = -1, hi = -1;
    const flush = () => {
        if (hi <= lo) return;
        while (next < runs.length && runs[next].end <= lo) next++;
        if (next === runs.length || runs[next].start >= hi) {
            write(lo, hi);
            return;
        }
        // Reduce WebIDL calls without turning compact runs at the ends into
        // writes. Each wide instance is 128 bytes. Never bridge more than
        // 8 KiB per gap or 32 KiB and 25% cumulatively per dirty span.
        let budget = coalesce ? Math.min(256, Math.floor((hi - lo) / 4)) : 0;
        let first = -1, end = -1;
        while (lo < hi) {
            const run = runs[next];
            const limit = run ? Math.min(run.start, hi) : hi;
            if (lo < limit) {
                const gap = lo - end;
                if (first < 0) first = lo;
                else if (gap <= 64 && gap <= budget) budget -= gap;
                else {
                    write(first, end);
                    first = lo;
                }
                end = limit;
            }
            if (limit >= hi || run.end >= hi) break;
            lo = Math.max(lo, run.end);
            next++;
        }
        if (first >= 0) write(first, end);
    };
    while (change < dirty.length || old < previous.length) {
        const range = change < dirty.length && (old === previous.length || dirty[change].start <= previous[old].start)
            ? dirty[change++] : previous[old++];
        if (range.start >= count) break;
        if (range.start > hi) { flush(); lo = range.start; }
        hi = Math.min(count, Math.max(hi, range.end));
    }
    flush();
}

export function glyphSegments(runs, start, length, image, glyph, draw) {
    const end = start + length;
    for (let i = firstRun(runs, start); i < runs.length && runs[i].start < end; i++) {
        const run = runs[i];
        if (start < run.start) draw(start, run.start - start, image, glyph);
        const lo = Math.max(start, run.start), hi = Math.min(end, run.end);
        draw(lo, hi - lo, image, glyph, run.first + lo - run.start, run.block);
        start = hi;
    }
    if (start < end) draw(start, end - start, image, glyph);
}

// The image sampler's one-tap variant is exact at integer origins. A tiny crop
// residual is safe only on a clamped unit span, never a repeated tile.
export function isUnitAlignedImage(a, i = 0) {
    if (a[i+17] !== 7 || !(a[i+18] >= 0 && a[i+18] <= 255 && a[i+19] >= 0 && a[i+19] <= 16)) return false;
    const u = a[i+20], v = a[i+21], w = a[i+22], h = a[i+23];
    if (!Number.isInteger(u) || !Number.isInteger(v) || u < 0 || v < 0 || u > 1048576 || v > 1048576) return false;
    const x = a[i], y = a[i+1], width = a[i+2], height = a[i+3];
    if (Math.fround(a[i+19] + 0.5) < 2) {
        return Number.isInteger(x) && Number.isInteger(y) && Number.isInteger(width) && Number.isInteger(height) &&
            Math.abs(x) <= 1048576 && Math.abs(y) <= 1048576 && width >= 1 && height >= 1 &&
            width <= 16384 && height <= 16384 && Math.abs(w-width) <= 1/4096 && Math.abs(h-height) <= 1/4096;
    }
    return Number.isInteger(a[i+12]) && Number.isInteger(a[i+13]) &&
        Math.abs(a[i+12]) <= 65536 && Math.abs(a[i+13]) <= 65536 &&
        Number.isInteger(w) && Number.isInteger(h) && w === a[i+14] && h === a[i+15] &&
        w >= 1 && h >= 1 && w <= 16384 && h <= 16384 &&
        Math.abs(x) <= 65536 && Math.abs(y) <= 65536 &&
        Math.abs(Math.fround(x+width)) <= 65536 && Math.abs(Math.fround(y+height)) <= 65536;
}

function promotable(a, i) {
    return isUnitAlignedImage(a, i) && !(Math.fround(a[i+18] + 0.5) & 4);
}

export class UnitImagePromoter {
    constructor() {
        this.scratch = new Uint32Array(0);
    }

    write(instances, bits, start, end, upload) {
        let first = start, last = end;
        while (first < end && !promotable(instances, first * words)) first++;
        if (start < first) upload(start, first, instances, start);
        if (first === end) return;
        while (!promotable(instances, (last-1) * words)) last--;
        const count = (last - first) * words;
        this.scratch = grow(this.scratch, count, words);
        this.scratch.set(bits.subarray(first * words, last * words));
        const copy = new Float32Array(this.scratch.buffer, 0, count);
        for (let i = 0; i < count; i += words) {
            if (promotable(copy, i)) copy[i+18] = Math.fround(copy[i+18] + 0.5) | 4;
        }
        upload(first, last, copy, 0);
        if (last < end) upload(last, end, instances, last);
    }
}
