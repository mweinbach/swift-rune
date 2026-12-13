// Pack captures by blur depth. A child must finish filtering before an
// enclosing capture can sample it. Front-to-back packing order never changes
// the painter order in either the captures or the final composites.
import { groupBlurPlan, roundUp } from './rune-blur-kernel.mjs';
import { primitiveBounds } from './rune-webgl-layers.mjs';

const byHeight = (a, b) => b.h - a.h || b.w - a.w || a.tile.begin - b.tile.begin;
const byPainter = (a, b) => a.tile.begin - b.tile.begin;
const bucket = (n, cap) => Math.min(cap, roundUp(n, 64));

function bestPage(ordered, cap) {
    let area = 0, widest = 0;
    for (const {w, h} of ordered) {
        area += (w + 1) * (h + 1);
        widest = Math.max(widest, w);
    }
    const square = Math.min(cap, Math.ceil(Math.sqrt(area)));
    const columns = Math.max(1, Math.floor(square / (widest + 1)));
    const widths = new Set([bucket(Math.max(square, widest), cap)]);
    for (let delta = -3; delta <= 4; ++delta) {
        widths.add(bucket(Math.max(1, columns + delta) * (widest + 1) - 1, cap));
    }
    widths.add(cap);
    let best;
    for (const width of widths) {
        let x = 0, y = 0, row = 0, maxX = 0, maxY = 0;
        const packed = [];
        for (const item of ordered) {
            const {w, h, tile} = item;
            if (x + w > width) {
                if (y + row + 1 + h > cap) continue;
                y += row + 1;
                row = x = 0;
            }
            if (y + h > cap) continue;
            packed.push({tile, rect: [x, y, w, h]});
            maxX = Math.max(maxX, x + w);
            maxY = Math.max(maxY, y + h);
            row = Math.max(row, h);
            x += w + 1;
        }
        const w = bucket(maxX, cap), h = bucket(maxY, cap);
        if (!best || packed.length > best.packed.length ||
            packed.length === best.packed.length && w * h < best.w * best.h) best = {w, h, packed};
    }
    return best;
}

function packPages(pages, tiles, cap) {
    let ordered = tiles.map(tile => ({tile, w: tile.bounds[2], h: tile.bounds[3]})).sort(byHeight);
    while (ordered.length) {
        const page = bestPage(ordered, cap);
        page.packed.sort(byPainter);
        const work = [];
        let w = 0, h = 0;
        for (const {tile, rect} of page.packed) {
            if (tile.blur.reduced) work.push({tile, w: tile.blur.rw, h: tile.blur.rh});
            else if (tile.blur.sigma > 1.33) {
                w = Math.max(w, rect[0] + rect[2]);
                h = Math.max(h, rect[1] + rect[3]);
            }
        }
        const scratch = work.length ? bestPage(work.sort(byHeight), cap) : null;
        if (scratch && scratch.packed.length !== work.length) {
            // A different aspect ratio after reduction can change shelf order.
            const half = page.packed.length >> 1;
            packPages(pages, page.packed.slice(0, half).map(p => p.tile), cap);
            packPages(pages, page.packed.slice(half).map(p => p.tile), cap);
        } else {
            page.scratch = [Math.max(bucket(w, cap), scratch?.w ?? 0), Math.max(bucket(h, cap), scratch?.h ?? 0)];
            page.reduced = !!scratch;
            for (const {tile, rect} of scratch?.packed ?? []) tile.work = rect;
            for (const {tile, rect} of page.packed) {
                tile.page = pages.length;
                tile.rect = rect;
            }
            pages.push(page);
        }
        if (ordered.length === page.packed.length) break;
        const placed = new Set(page.packed.map(p => p.tile));
        ordered = ordered.filter(p => !placed.has(p.tile));
    }
}

function translate(q, dx, dy) {
    const kind = q[17];
    q[0] += dx;
    q[1] += dy;
    if (kind === 5 || kind === 6 || ((kind === 2 || kind === 8) && q[7] > 0)) {
        q[4] += dx;
        q[5] += dy;
    }
    if (kind === 5 || kind === 6) { q[6] += dx; q[7] += dy; }
    if (kind === 6) { q[20] += dx; q[21] += dy; }
    if (kind === 7 && q[19] > 1.5) { q[12] += dx; q[13] += dy; }
    for (let k = 24; k < 28; ++k) if (Math.abs(q[k]) < 1e6) q[k] += k & 1 ? dy : dx;
}

function composite(q, tile) {
    q.set(tile.marker);
    q.set(tile.bounds);
    q.set(tile.rect, 20);
    const {tx, sigma} = tile.blur;
    q[18] = 0;
    q.fill(0, 12, 16);
    if (sigma <= 1.33) {
        q[18] = tx[1];
        for (let k = 4; k < tx.length; k += 4) q.set(tx.subarray(k, k + 2), 10 + k / 2);
    }
}

// Five bilinear sample pairs fit the fixed instance payload. Larger kernels
// carry an exponent and normalization for the fragment shader instead.
function kernel(q, tile, axis) {
    const {tx, ty, sx, sy, sigma} = tile.blur;
    const taps = axis ? ty : tx;
    if (taps.length > 24) {
        const scale = axis ? sy : sx;
        const variance = Math.max(1e-6, sigma * sigma - (scale * scale - 1) / 4) / (scale * scale);
        const radius = Math.min(48, Math.ceil(Math.sqrt(variance) * 3));
        let sum = 1;
        for (let k = 1; k <= radius; ++k) sum += 2 * Math.exp(-0.5 * k * k / variance);
        q.set([-0.5 / variance, 1 / sum, radius], 8);
        q[19] = -1;
    } else {
        q[8] = taps[1];
        for (let k = 4; k < taps.length; k += 4) q.set(taps.subarray(k, k + 2), 7 + k / 2);
        q[19] = taps.length / 4 - 1;
    }
}

function collect({instances, surfaces, layerFilters, elementShaders}, rects, cap, first) {
    const scopes = [], stack = [], positions = new Set(surfaces.map(s => s.before));
    // A repeated group of identical tiles needs only one Gaussian kernel.
    const recipes = new Map();
    function recipe([, , w, h], sigma) {
        let sizes = recipes.get(sigma);
        if (!sizes) recipes.set(sigma, sizes = new Map());
        const key = w * 8193 + h;
        if (!sizes.has(key)) sizes.set(key, groupBlurPlan(w, h, sigma));
        return sizes.get(key);
    }
    for (let i = first; i < instances.length / 32; ++i) {
        const base = i * 32, kind = instances[base + 17], parent = stack.at(-1);
        if (parent && positions.has(i)) parent.eligible = false;
        if (kind === 8) {
            const marker = instances.subarray(base, base + 32);
            const bounds = rects.get(i);
            const blocked = parent?.blocked || (parent?.marker[16] & 1) !== 0;
            const eligible = !blocked && marker[16] === 0 && marker[19] === 0 && marker[13] === 0 &&
                marker[18] > 0.05 && Number.isFinite(marker[18]) &&
                !layerFilters?.has(i) && !elementShaders?.has(i) && bounds &&
                bounds[2] > 0 && bounds[3] > 0 && bounds[2] <= cap && bounds[3] <= cap;
            const scope = {begin: i, marker, bounds, parent, blocked, eligible, captures: 0};
            stack.push(scope);
            scopes.push(scope);
        } else if (kind === 9) {
            const tile = stack.pop();
            tile.end = i;
            if (tile.eligible) tile.blur = recipe(tile.bounds, tile.marker[18]);
            if (tile.parent && !tile.blur) tile.parent.eligible = false;
        } else if (parent) {
            if (kind === 12 || kind === 13) parent.eligible = false;
            ++parent.captures;
        }
    }
    return {tiles: scopes.filter(s => s.blur), positions};
}

export function planBlurAtlas(scene, rects, maxSize, first = 0) {
    if (!rects.size || !(maxSize > 0)) return null;
    const cap = Math.min(maxSize, 8192);
    const {tiles, positions} = collect(scene, rects, cap, first);
    if (!tiles.length) return null;
    const byDepth = [], begins = new Map();
    let capacity = 0;
    for (const tile of tiles) {
        tile.depth = tile.parent?.blur ? tile.parent.depth + 1 : 0;
        (byDepth[tile.depth] ??= []).push(tile);
        begins.set(tile.begin, tile);
        capacity += tile.captures + 1 + (tile.blur.reduced ? 4 : tile.blur.sigma > 1.33 ? 2 : 0);
    }
    const pages = [];
    for (let depth = byDepth.length - 1; depth >= 0; --depth) packPages(pages, byDepth[depth], cap);
    const records = new Float32Array(capacity * 32), roots = new Map();
    let cursor = 0, passes = 0, draws = 0;
    const next = () => {
        const offset = cursor++ * 32;
        return records.subarray(offset, offset + 32);
    };
    for (const page of pages) {
        page.first = cursor;
        page.commands = [];
        const push = (source, scissor) => {
            const last = page.commands.at(-1);
            if (last && last.source === source && last.scissor === scissor) ++last.count;
            else page.commands.push({source, first: cursor, count: 1, scissor});
        };
        for (const {tile, rect} of page.packed) {
            const [x, y, w, h] = tile.bounds;
            const dx = rect[0] - x, dy = rect[1] - y;
            for (let i = tile.begin + 1; i < tile.end; ++i) {
                const child = begins.get(i);
                if (child) {
                    push(child.page, rect);
                    const q = next();
                    composite(q, child);
                    translate(q, dx, dy);
                    i = child.end;
                } else {
                    const [l, t, r, b] = primitiveBounds(scene.instances, i);
                    push(null, l >= x && t >= y && r <= x + w && b <= y + h ? null : rect);
                    const q = next();
                    q.set(scene.instances.subarray(i * 32, i * 32 + 32));
                    translate(q, dx, dy);
                }
            }
        }
        draws += page.commands.length;
        // Full-resolution horizontal and vertical, then reduced prefilter,
        // horizontal, vertical and resolve. Scratch can be shared across pages.
        for (const [reduced, mode, src, dst] of [
            [false, 0, -1, 0], [false, 1, 0, -1], [true, 2, -1, 0],
            [true, 0, 0, 1], [true, 1, 1, 0], [true, 3, 0, -1]
        ]) {
            const start = cursor;
            for (const {tile, rect} of page.packed) {
                if (tile.blur.sigma <= 1.33 || tile.blur.reduced !== reduced) continue;
                const q = next();
                q.set(mode === 3 ? rect : tile.work ?? rect);
                q.set(mode === 2 ? rect : tile.work ?? rect, 4);
                if (mode <= 1) kernel(q, tile, mode);
            }
            if (cursor > start) {
                page.commands.push({first: start, count: cursor - start, src, dst, mode});
                ++passes;
                ++draws;
            }
        }
        page.end = cursor;
    }
    let run;
    for (const tile of tiles) if (tile.depth === 0) {
        if (run && run.page === tile.page && run.end + 1 === tile.begin && !positions.has(tile.begin)) {
            ++run.count;
            run.end = tile.end;
        } else {
            run = {first: cursor, count: 1, page: tile.page, end: tile.end};
            roots.set(tile.begin, run);
        }
        composite(next(), tile);
    }
    return {pages, records, roots, stats: {pages: pages.length, tiles: tiles.length,
        passes, draws: draws + roots.size, reusedPages: 0}};
}

// Retain only the exact capture and filter inputs for a pooled page. The
// final composite runs every frame, so varying its opacity or small-kernel
// weights does not invalidate the page. Symbols track writes to sampled
// texture pages without retaining their textures or the WASM scene.
function pageInputs(page, records, backend, pages) {
    const {driver, fadeStops} = backend;
    const key = [driver.srgbBlend, fadeStops[0], fadeStops[1], page.packed.length];
    for (const {tile, rect} of page.packed) key.push(...rect, ...tile.bounds, tile.depth);
    for (const cmd of page.commands) {
        key.push(cmd.mode, cmd.count, cmd.src, cmd.dst, cmd.source, !!cmd.scissor);
        if (cmd.scissor) key.push(...cmd.scissor);
        if (cmd.mode !== undefined) continue;
        if (cmd.source !== null) {
            // Pages are packed deepest first. If a child needs to redraw,
            // every parent that samples it needs to redraw as well.
            const child = pages[cmd.source];
            if (!child?.blurPage) return null;
            key.push(child.blurPage.identity);
            continue;
        }
        for (let i = cmd.first; i < cmd.first + cmd.count; ++i) {
            const k = i * 32, kind = records[k + 17];
            if (kind === 7) {
                const index = Math.max(0, Math.trunc(records[k + 16]));
                key.push(driver.imagePages[index]?.contentID);
            } else if (kind === 2) {
                if (driver.drawingOutlines) return null;
                const index = Math.max(0, Math.trunc(records[k + 18]));
                const glyph = driver.glyphPages[index < driver.glyphPages.length ? index : 0];
                key.push(glyph?.contentID);
            }
        }
    }
    // Use words, not numeric float equality, for packed half-float lanes.
    const bits = new Uint32Array(records.buffer, records.byteOffset + page.first * 128,
                                 (page.end - page.first) * 32);
    return {key, bits};
}

function sameSequence(a, b) {
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; ++i) if (a[i] !== b[i]) return false;
    return true;
}

// Scratch targets can return to the pool as soon as the last page resolves.
// Captures stay live until their painter-ordered root composites are drawn.
export function drawBlurAtlas(plan, backend) {
    const pages = [], scratch = [];
    let width = 0, height = 0, reduced = false;
    // Reserve matching pages before any checkout can repurpose their targets.
    // Bound CPU retention on exceptional frames without restricting rendering.
    const reusable = backend.pool && plan.records.byteLength <= 2 * 1024 * 1024;
    for (const [index, page] of plan.pages.entries()) {
        if (reusable) {
            const input = pageInputs(page, plan.records, backend, pages);
            const target = input && backend.pool.find(t => !t.inUse && t.blurPage &&
                (!t.blurPage.submission || t.blurPage.submission.submitted) &&
                t.width === page.w && t.height === page.h && t.format === backend.driver.layerFormat &&
                sameSequence(t.blurPage.key, input.key) && sameSequence(t.blurPage.bits, input.bits));
            if (target) {
                pages[index] = target;
                target.used = target.inUse = true;
                ++plan.stats.reusedPages;
                plan.stats.draws -= page.commands.length;
                for (const cmd of page.commands) if (cmd.mode !== undefined) --plan.stats.passes;
                continue;
            }
            page.inputs = input;
        }
        width = Math.max(width, page.scratch[0]);
        height = Math.max(height, page.scratch[1]);
        reduced ||= page.reduced;
    }
    if (width) scratch.push(backend.target(width, height));
    if (reduced) scratch.push(backend.target(width, height));
    for (const [index, page] of plan.pages.entries()) {
        if (pages[index]) continue;
        const target = backend.target(page.w, page.h);
        pages[index] = target;
        backend.clear(target);
        for (const cmd of page.commands) {
            if (cmd.mode !== undefined) {
                backend.pass(cmd, cmd.mode, scratch[cmd.src] ?? target, scratch[cmd.dst] ?? target);
            } else if (cmd.source === null) backend.capture(cmd, target);
            else backend.pass(cmd, 4, pages[cmd.source], target);
        }
        // A newly encoded child can also be referenced by a parent recorded
        // later in this same frame, after it acquired its new identity.
        if (reusable) {
            const input = page.inputs ?? pageInputs(page, plan.records, backend, pages);
            if (input) target.blurPage = {
                key: input.key, bits: input.bits.slice(), identity: Symbol(), submission: backend.submission
            };
        }
    }
    for (const temp of scratch) temp.inUse = false;
    return (index, target) => {
        const run = plan.roots.get(index);
        if (!run) return undefined;
        if (target) backend.pass(run, 4, pages[run.page], target);
        return run.end;
    };
}
