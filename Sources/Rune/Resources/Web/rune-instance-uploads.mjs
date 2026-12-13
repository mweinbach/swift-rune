import { CompactGlyphPlan, UnitImagePromoter, glyphSegments, wideWrites } from './rune-compact-glyphs.mjs';
import { instanceOcclusion } from './rune-instance-occlusion.mjs';
import { forEachAtlasPageRun } from './rune-web-packet.mjs';

const wordsPerInstance = 32, block = 64;

// Compare the wire bits, including signed zeros and unpublished float representations
// in effect payloads. The WASI buffer may be reused for input immediately after draw.
function equalInstance(a, b, index) {
    const end = (index + 1) * wordsPerInstance;
    for (let i = end - wordsPerInstance; i < end; i++) if (a[i] !== b[i]) return false;
    return true;
}

function bindingChanged(a, b, first, end) {
    for (let i = first * wordsPerInstance; i < end * wordsPerInstance; i += wordsPerInstance) {
        const kind = b[i + 17];
        if (a[i + 17] !== kind || (kind === 7 && a[i + 16] !== b[i + 16]) ||
            (kind === 2 && a[i + 18] !== b[i + 18])) return true;
    }
    return false;
}

export class RuneInstanceUploads {
    constructor() {
        this.snapshot = new Uint32Array(0);
        this.heldFloats = new Float32Array(this.snapshot.buffer);
        this.count = 0;
        this.imageCount = 0;
        this.glyphCount = 0;
        this.runs = null;
        this.batchResumedAt = 0;
        this.occludedBy = null;
        this.fences = [];
        this.compact = new CompactGlyphPlan();
        this.spare = new CompactGlyphPlan();
        this.promoter = new UnitImagePromoter();
        this.promoted = false;
        this.compactEnabled = false;
        this.unchangedSince = null;
    }

    // upload receives a half-open range of instance indices. The driver allocates its
    // GPU buffer first and sets replaced if its previous contents cannot be reused.
    prepare(scene, replaced, upload, driver) {
        const {instances, count, cycleRuns} = scene;
        const compact = !!driver?.compactGlyphsEnabled;
        const promote = !!driver?.promoteUnitImages;
        if (promote !== this.promoted) replaced = true;
        const dirty = [];
        const imageCount = scene.paged ? scene.imagePages.length : 0;
        const glyphCount = scene.paged ? scene.glyphPages.length : 0;
        let rebatch = count !== this.count || imageCount !== this.imageCount || glyphCount !== this.glyphCount;
        const incoming = new Uint32Array(instances.buffer, instances.byteOffset, instances.length);
        if (incoming.length > this.snapshot.length) {
            // A growing CPU snapshot is seeded in one write along with the GPU allocation.
            this.snapshot = new Uint32Array(2 ** Math.ceil(Math.log2(incoming.length)));
            this.heldFloats = new Float32Array(this.snapshot.buffer);
            replaced = true;
        }
        const fences = scene.surfaces?.length ? scene.surfaces.map(s => s.before).sort((a,b) => a - b) : [];
        let checkVisibility = replaced || count !== this.count || fences.length !== this.fences.length ||
            fences.some((fence, i) => fence !== this.fences[i]);
        const held = this.snapshot;
        const oldFloats = this.heldFloats;
        const write = (first, end) => {
            checkVisibility = true;
            dirty.push({start: first, end});
            if ((imageCount || glyphCount) && !rebatch && (!cycleRuns || scene.loopPatch)) rebatch = bindingChanged(oldFloats, instances, first, end);
            const start = first * wordsPerInstance;
            held.set(incoming.subarray(start, end * wordsPerInstance), start);
        };
        try {
            if (replaced || this.count === 0) {
                if (count) write(0, count);
            } else if (cycleRuns) {
                // The negotiated cycle packet guarantees all other instances are unchanged.
                for (const [begin, end] of cycleRuns) {
                    let first = begin;
                    while (first < end && equalInstance(held, incoming, first)) first++;
                    if (first < end) write(first, end);
                }
            } else {
                const shared = Math.min(this.count, count);
                let begin = -1, last = 0;
                const join = (first, end) => {
                    if (begin >= 0 && first > last + block) {
                        write(begin, last);
                        begin = -1;
                    }
                    if (begin < 0) begin = first;
                    last = end;
                };
                // For a block where every item moves, only its ends need comparing.
                for (let start = 0; start < shared; start += block) {
                    let first = start, end = Math.min(start + block, shared);
                    while (first < end && equalInstance(held, incoming, first)) first++;
                    if (first === end) continue;
                    while (end > first + 1 && equalInstance(held, incoming, end - 1)) end--;
                    join(first, end);
                }
                if (count > shared) join(shared, count);
                if (begin >= 0) write(begin, last);
            }
            const changed = dirty.length || count !== this.count || compact !== this.compactEnabled;
            const now = performance.now();
            const previous = this.compact;
            const next = changed ? this.spare : previous;
            if (changed) {
                next.clear();
                if (compact) next.pack(instances, count);
                if (next.glyphCount && !driver.syncCompact(next, previous)) next.clear();
                this.unchangedSince = null;
                const wide = (start, end) => {
                    if (promote) this.promoter.write(instances, incoming, start, end, upload);
                    else upload(start, end, instances, start);
                };
                wideWrites(dirty, previous.runs, next.runs, count, wide, true);
                this.compact = next;
                this.spare = previous;
            } else if (this.unchangedSince === null) {
                // Start timing at the first observed unchanged frame. Time spent
                // compiling the first pipeline is not renderer idle time.
                this.unchangedSince = now;
            } else if (now - this.unchangedSince >= 2000) {
                // The runs are still valid. A subsequent change re-seeds GPU data.
                if (previous.glyphs.length) previous.discardShadow();
                if (this.spare.glyphs.length) this.spare.discardShadow();
                if (this.promoter.scratch.length) this.promoter.scratch = new Uint32Array(0);
            }
            this.promoted = promote;
            this.compactEnabled = !!driver?.compactGlyphsEnabled;
            if (rebatch) {
                this.batchResumedAt = 0;
                if (imageCount) {
                    let prefix;
                    let runs = [];
                    const cut = dirty[0]?.start ?? Math.min(count, this.count);
                    if (cut > 0 && cut <= count && cut <= this.count && this.runs?.at(-1)?.end === this.count &&
                        imageCount === this.imageCount && glyphCount === this.glyphCount) {
                        // Reopen the last prefix run so a changed tail can extend
                        // it, even when the cut was at an old page boundary.
                        let lo = 0, hi = this.runs.length;
                        while (lo < hi) {
                            const mid = Math.floor((lo+hi)/2);
                            if (this.runs[mid].first < cut) lo = mid+1;
                            else hi = mid;
                        }
                        if (lo) {
                            runs = this.runs.slice(0, lo-1);
                            prefix = this.runs[lo-1];
                            this.batchResumedAt = cut;
                        }
                    }
                    forEachAtlasPageRun(instances, this.batchResumedAt, count-this.batchResumedAt, imageCount, glyphCount,
                        (first, length, image, glyph) => runs.push({first, end: first + length, image, glyph}), prefix);
                    this.runs = runs;
                } else this.runs = null;
            }
            if (checkVisibility) {
                this.occludedBy = instanceOcclusion(instances, count, fences);
                this.fences = fences;
            }
            this.count = count;
            this.imageCount = imageCount;
            this.glyphCount = glyphCount;
        } catch (error) {
            // Some queue writes may have succeeded. Retry every live byte on the next frame.
            this.occludedBy = null;
            this.count = 0;
            this.compact.clear();
            this.spare.clear();
            this.runs = null;
            throw error;
        }
    }

    // A moving split changes cross-range occlusion, even if static instances
    // are byte-identical. Its chrome patches are fixed-width rects outside
    // the retained span, so atlas and compact-glyph runs remain valid.
    applyPose(scene, upload) {
        const {pose: {chrome}, count} = scene;
        if (count !== this.count) throw Error('Missing Rune pose instance buffer');
        const held = this.snapshot;
        for (const {slot} of chrome) {
            const base = slot * wordsPerInstance;
            if (held[base + 17] || held[base + 28] || held[base + 29] || held[base + 30] || held[base + 31])
                throw Error('Rune pose patch does not target a resident rectangle');
        }
        this.occludedBy = null;
        try {
            for (const {slot, data} of chrome) {
                upload(slot, data);
                held.set(data, slot * wordsPerInstance);
            }
        } catch (error) {
            this.count = 0;
            throw error;
        }
    }

    // Call only on a fresh whole-target clear with matching attachment
    // format and ordinary shaders. The held stream includes pose patches,
    // including an optional stationary chrome quad occupying slot zero.
    groundOffset({count, width, height, surfaces, clear, pose}) {
        if (!count || count !== this.count || !width || !height || surfaces?.length ||
            (pose && !pose.start)) return 0;
        const i = this.heldFloats;
        if (i[17] !== 0 || i[16] !== 0 || !(i[18] >= 0 && i[18] <= 0.5) || i[11] !== 1) return 0;
        for (let lane = 0; lane < 4; lane++) {
            if (i[4 + lane] !== 0 || i[20 + lane] !== 0 || this.snapshot[28 + lane] !== 0 ||
                !Number.isFinite(clear[lane]) || !Object.is(i[8 + lane], clear[lane])) return 0;
        }
        // Match the shader's f32 edge distances even when the approximate
        // bounds test rounds a subpixel gap up to the full viewport.
        const f = Math.fround;
        for (let axis = 0; axis < 2; axis++) {
            const size = i[2 + axis], origin = i[axis], extent = axis ? height : width;
            const lo = i[24 + axis], hi = i[26 + axis];
            if (!(origin >= -1e6 && origin <= 0 && size > 0 && size <= 2e6 && f(origin + size) >= extent &&
                Number.isFinite(lo) && Number.isFinite(hi) && lo <= 0 && hi >= extent)) return 0;
            const half = f(size * 0.5), center = f(origin + half);
            if (f(Math.abs(f(0.5 - center)) - half) > -0.5 ||
                f(Math.abs(f(extent - 0.5 - center)) - half) > -0.5) return 0;
        }
        return 1;
    }

    // Layers, damage and surface insertion cut the frame at arbitrary indices.
    // Intersect just the resident runs covering that slice.
    forEachRun(first, count, draw, cullEnd = this.count) {
        if (!count) return;
        const map = this.occludedBy;
        const compact = this.compact.runs;
        if (compact.length) {
            const issue = draw;
            draw = (start, length, image, glyph) => glyphSegments(compact, start, length, image, glyph, issue);
        }
        if (!map) return this._pageRuns(first, count, draw);
        const end = first + count;
        let i = first;
        while (i < end) {
            while (i < end && map[i] < cullEnd) i++;
            const start = i;
            while (i < end && !(map[i] < cullEnd)) i++;
            if (i > start) this._pageRuns(start, i - start, draw);
        }
    }

    _pageRuns(first, count, draw) {
        if (!this.runs) {
            draw(first, count, 0, 0);
            return;
        }
        const end = first + count, runs = this.runs;
        let lo = 0, hi = runs.length;
        while (lo < hi) {
            const mid = Math.floor((lo + hi) / 2);
            if (runs[mid].end <= first) lo = mid + 1;
            else hi = mid;
        }
        for (let i = lo; i < runs.length && runs[i].first < end; i++) {
            const run = runs[i], start = Math.max(first, run.first);
            draw(start, Math.min(end, run.end) - start, run.image, run.glyph);
        }
    }
}
